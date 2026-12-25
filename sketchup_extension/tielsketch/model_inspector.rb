# frozen_string_literal: true

module TielSketch
  # Created for one command. All references stay on the UI thread.
  class ModelInspector
    LENGTHS = %w[in ft mm cm m yd].freeze
    FORMATS = %w[decimal architectural engineering fractional].freeze
    TYPES = { 'Edge' => :edges, 'Face' => :faces, 'Group' => :groups,
              'ComponentInstance' => :component_instances }.freeze
    ROOT_LIMIT = 250_000
    MEMO_LIMIT = 4096

    def initialize(model, params, &checkpoint)
      @m, @params, @checkpoint = model, params, checkpoint
      @visited = 0
    end

    def visit
      @visited += 1
      raise Fault, 'LIMIT' if @visited > ROOT_LIMIT
      @checkpoint.call if (@visited % 128).zero?
    end

    # Skipping a repeated expansion still consumes the full logical budget.
    def charge(amount)
      prior = @visited
      @visited += amount
      raise Fault, 'LIMIT' if @visited > ROOT_LIMIT
      @checkpoint.call if prior / 128 != @visited / 128
    end

    def text(value)
      return nil if value.nil?
      value.to_s.encode('UTF-8', invalid: :replace, undef: :replace).byteslice(0, 4096).scrub('')
    end

    def pid(item)
      value = item.persistent_id if item.respond_to?(:persistent_id)
      value.to_s if value && value.positive?
    rescue ArgumentError, TypeError, NotImplementedError
      nil
    end

    def path(items)
      ids = items.map { |item| pid(item) }
      ids.join('.') unless ids.any?(&:nil?)
    end

    def xyz(point)
      point.to_a.map { |x| x.to_f * 25.4 }
    end

    def bounds(box, transform = nil)
      return { unit: 'mm', empty: true } unless box.valid?
      if transform
        world = Geom::BoundingBox.new
        8.times { |i| world.add(box.corner(i).transform(transform)) }
        box = world
      end
      low = xyz(box.min)
      high = xyz(box.max)
      { unit: 'mm', empty: false, min: low, max: high, center: xyz(box.center),
        width: high[0] - low[0], depth: high[1] - low[1], height: high[2] - low[2] }
    end

    def camera(cam)
      return nil unless cam
      { position: xyz(cam.eye), target: xyz(cam.target), length_unit: 'mm',
        up: cam.up.to_a.map(&:to_f), projection: cam.perspective? ? 'perspective' : 'parallel',
        fov_deg: cam.perspective? ? cam.fov : nil }
    end

    def units
      opt = @m.options['UnitsOptions']
      code = opt['LengthUnit']
      fmt = opt['LengthFormat']
      area, volume = opt['AreaUnit'], opt['VolumeUnit']
      { display_unit: LENGTHS[code], length_code: code, length_precision: opt['LengthPrecision'],
        length_format: FORMATS[fmt], format_code: fmt, internal_length: 'in',
        area_unit: area && "#{LENGTHS[area]}2", volume_unit: volume && "#{LENGTHS[volume]}3",
        area_precision: opt['AreaPrecision'], volume_precision: opt['VolumePrecision'],
        independent_area_volume_settings: fmt.zero? }
    end

    def active
      { title: text(@m.title), path: @m.path.empty? ? nil : text(@m.path),
        saved: !@m.path.empty?, modified: @m.respond_to?(:modified?) ? @m.modified? : nil,
        editing_context: path(@m.active_path || []) }
    end

    def resources
      definitions = 0
      @m.definitions.each do |definition|
        visit
        definitions += 1 unless definition.group? || definition.image?
      end
      { component_definitions: definitions, all_definitions: @m.definitions.length,
        materials: @m.materials.length, tags: @m.layers.length, scenes: @m.pages.count,
        selection: @m.selection.length }
    end

    def counts
      { total: 0, edges: 0, faces: 0, groups: 0, component_instances: 0 }
    end

    def container?(e)
      e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
    end

    def tally(counter, e)
      key = TYPES[e.typename]
      counter[:total] += 1
      counter[key] += 1 if key
    end

    def statistics(expand)
      root = counts
      expanded = counts
      unique = counts
      seen = {}
      memo = {}
      walk = lambda do |entities, level, ancestors, first|
        height = 0
        entities.each do |e|
          visit
          tally(root, e) if level.zero?
          next unless expand
          tally(expanded, e)
          tally(unique, e) if first && level.positive?
          next unless container?(e)
          definition = e.definition
          raise Fault, 'LIMIT' if level >= 32 || ancestors.include?(definition)
          if memo.key?(definition)
            totals, nested = memo.fetch(definition)
            raise Fault, 'LIMIT' if level + 1 + nested > 32
            charge(totals[:total])
            totals.each { |key, count| expanded[key] += count }
          else
            unseen = !seen.key?(definition)
            seen[definition] = true
            prior = expanded.dup if unseen && memo.size < MEMO_LIMIT
            nested = walk.call(definition.entities, level + 1, ancestors + [definition], unseen)
            if prior && memo.size < MEMO_LIMIT
              expanded.each { |key, count| prior[key] = count - prior[key] }
              memo[definition] = [prior, nested]
            end
          end
          height = [height, 1 + nested].max
        end
        height
      end
      walk.call(@m.entities, 0, [], true)
      info = resources.merge(root: root)
      return info unless expand
      info.merge(expanded: expanded, unique_referenced_definitions: seen.length,
                 unique_definition_contents: unique)
    end

    def entity(e, parents)
      items = parents + [e]
      # SketchUp exposes active-context geometry in model coordinates. Avoid
      # double-transforming it when editing an instance.
      context = @m.active_path || []
      transform = if parents.empty? || parents == context
                    nil
                  elsif context.empty?
                    Sketchup::InstancePath.new(parents).transformation
                  end
      box = e.respond_to?(:bounds) ? bounds(e.bounds, transform) : nil
      { type: e.typename, name: e.respond_to?(:name) ? text(e.name) : nil,
        definition: container?(e) ? text(e.definition.name) : nil,
        persistent_id: pid(e), instance_path: path(items), depth: items.length,
        tag: e.respond_to?(:layer) ? text(e.layer&.name) : nil,
        material: e.respond_to?(:material) ? text(e.material&.display_name) : nil,
        bounds: box, bounds_frame: !context.empty? && !parents.empty? && parents != context ? 'parent' : 'model',
        locked: e.respond_to?(:locked?) ? e.locked? : nil,
        visible: e.respond_to?(:visible?) ? e.visible? : nil,
        tag_display_name: e.respond_to?(:layer) ? text(e.layer&.display_name) : nil,
        tag_visible: e.respond_to?(:layer) ? e.layer&.visible? : nil }
    end

    def lookup
      key = @params.fetch('instance_path')
      begin
        instance = @m.instance_path_from_pid_path(key)
        raise Fault, 'ENTITY_NOT_FOUND' unless instance && instance.valid?
        items = instance.to_a
        leaf = items.last
        unless leaf && leaf.valid? && leaf.model == @m && path(items) == key && pid(leaf) == @params['persistent_id']
          raise Fault, 'ENTITY_NOT_FOUND'
        end
        entity(leaf, items[0...-1])
      rescue ArgumentError, TypeError, RangeError
        raise Fault, 'ENTITY_NOT_FOUND'
      end
    end

    # Defer per-item serialization until it falls within the requested window.
    def page
      offset, limit = @params.values_at('offset', 'limit')
      rows = []
      @index = 0
      @spans = {}
      more = catch(:extra_row) do
        emit = lambda do |&serialize|
          throw :extra_row, true if rows.length == limit
          rows << serialize.call if @index >= offset
          @index += 1
        end
        yield emit
        false
      end
      { items: rows, offset: offset, next_offset: more ? offset + rows.size : nil }
    end

    def hierarchy(entities, parents, depth, emit)
      entities.each do |e|
        visit
        next unless container?(e)
        emit.call { entity(e, parents) }
        next if depth <= 1
        definition = e.definition
        # Only bypass complete, already measured subtrees before the window.
        # Never cache native row data, paths, transforms or cross-request state.
        if @index >= @params['offset']
          hierarchy(definition.entities, parents + [e], depth - 1, emit)
          next
        end
        key = [definition, depth]
        span = @spans[key]
        if span && @index + span[0] <= @params['offset']
          @index += span[0]
          charge(span[1])
          next
        end
        first, visits = @index, @visited
        hierarchy(definition.entities, parents + [e], depth - 1, emit)
        @spans[key] = [@index - first, @visited - visits] if @spans.size < MEMO_LIMIT
      end
    end

    def collection(command, emit)
      case command
      when 'get_selected_entities'
        @m.selection.each { |e| visit; emit.call { entity(e, @m.active_path || []) } }
      when 'get_groups', 'get_components'
        kind = command == 'get_groups' ? Sketchup::Group : Sketchup::ComponentInstance
        @m.entities.each do |e|
          visit
          emit.call { entity(e, []) } if e.is_a?(kind)
        end
      when 'get_materials'
        @m.materials.each do |m|
          visit
          emit.call do
            { name: text(m.name), display_name: text(m.display_name), rgb: m.color.to_a.first(3),
              opacity: m.alpha, textured: !m.texture.nil? }
          end
        end
      when 'get_tags'
        @m.layers.each do |tag|
          visit
          emit.call do
            { name: text(tag.name), visible: tag.visible?, folder: text(tag.folder&.name),
              display_name: text(tag.display_name) }
          end
        end
      when 'get_scenes'
        @m.pages.each do |scene|
          visit
          emit.call do
            { name: text(scene.name), description: text(scene.description), persistent_id: pid(scene),
              uses_camera: scene.use_camera?, camera: camera(scene.camera) }
          end
        end
      when 'get_model_hierarchy'
        hierarchy(@m.entities, [], @params.fetch('depth'), emit)
      else
        raise Fault, 'UNSUPPORTED'
      end
    end

    def read(command)
      case command
      when 'get_active_model' then active
      when 'get_model_info'
        active.merge(statistics(false)).merge(description: text(@m.description), units: units, bounds: bounds(@m.bounds))
      when 'get_model_units' then units
      when 'get_model_statistics' then statistics(true)
      when 'get_entity_info' then lookup
      when 'get_model_bounds' then bounds(@m.bounds)
      when 'get_camera_info' then camera(@m.active_view.camera)
      else page { |emit| collection(command, emit) }
      end
    end
  end
end
