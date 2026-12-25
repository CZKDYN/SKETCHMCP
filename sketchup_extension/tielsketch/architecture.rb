# frozen_string_literal: true

module TielSketch
  # No caller-supplied destination or entity handle. Identity is checked against
  # the native graph and the saved model registry on every plan, apply and read.
  class Architecture
    include ArchitecturalGeometry
    attr_reader :before, :preview
    DICT = ArchitecturalGeometry::DICT
    SCHEMA = 1

    def initialize(model, params)
      @m, @params, @tol = model, params, params.fetch('tolerance_mm', 0.1)
      @objects, @cores, @families, @previous = {}, {}, {}, {}
      @caps = {}
      @count = 0
      check(!@m.active_path, 'EDIT_CONTEXT')
      # Earlier development fixtures used the general attributes dictionary.
      # Never treat those unqualified files as empty or silently rebind them.
      check(!@m.get_attribute('TielSketch', 'registry'), 'ARCH_UNSUPPORTED')
      @index = parse(@m.get_attribute(DICT, 'registry', '{}'))
      scan(@m.entities)
      assert_arch(@objects.keys.sort == @index.keys.sort, 'ARCH_CONFLICT')
      @objects.each do |id, obj|
        @id = id
        record = parse(obj.get_attribute(DICT, 'record'))
        spec = record['parameters']
        assert_arch(spec.is_a?(Hash) && spec['id'] == id && record['schema'] == SCHEMA &&
                    record['owner'] == DICT && @index.dig(id, 'pid') == obj.persistent_id, 'ARCH_CONFLICT')
        @previous[id] = spec
        if spec['host']
          host = @objects[spec['host']]
          assert_arch(host && obj.parent == host.definition, 'ARCH_CONFLICT')
        else
          assert_arch(obj.is_a?(Sketchup::Group) && obj.parent == @m, 'ARCH_CONFLICT')
          cores = obj.entities.grep(Sketchup::Group).select { |g| g.get_attribute(DICT, 'core') == id }
          assert_arch(cores.size == 1, 'ARCH_CONFLICT')
          @cores[id] = cores.first
          if spec['fitted']
            caps = obj.entities.grep(Sketchup::Group).select { |g| g.get_attribute(DICT, 'cap') == id }
            assert_arch(caps.size == 1, 'ARCH_CONFLICT')
            @caps[id] = caps.first
          end
        end
        assert_arch(@index.fetch(id)['digest'] == digest(obj, record), 'ARCH_CONFLICT')
      end
    rescue JSON::ParserError, TypeError, KeyError, NoMethodError
      raise Fault, 'ARCH_CONFLICT'
    end

    def parse(s)
      assert_arch(s.is_a?(String) && s.bytesize <= 100_000, 'ARCH_CONFLICT')
      obj = JSON.parse(s)
      assert_arch(obj.is_a?(Hash), 'ARCH_CONFLICT')
      obj
    end

    def assert_arch(ok, code)
      return if ok
      raise Fault, (@id && ArchitecturalRules::KEY.match?(@id.to_s) ? "#{code}|#{@id}" : code)
    end

    def container?(e) = e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)

    def scan(entities, depth = 0)
      check(depth <= 31, 'ARCH_LIMIT')
      entities.each do |e|
        @count += 1
        check(@count <= 60_000, 'ARCH_LIMIT')
        next unless container?(e)
        key = e.get_attribute(DICT, 'id')
        if key
          @id = key
          assert_arch(key.is_a?(String) && ArchitecturalRules::KEY.match?(key) && !@objects.key?(key), 'ARCH_CONFLICT')
          @objects[key] = e
        else
          assert_arch(!e.get_attribute(DICT, 'record'), 'ARCH_CONFLICT')
        end
        scan(e.definition.entities, depth + 1)
      end
    end

    # Encode as fixed-point integers. Equivalent matrices may round-trip with
    # different signs on zero, which must not cause false manual-edit alarms.
    def quantize(values) = values.map { |v| (v.to_f * 10_000_000).round }

    def fingerprint(e)
      if container?(e)
        children = e.definition.entities.map { |o| fingerprint(o) }.sort_by(&:first)
        return [e.persistent_id, e.definition.persistent_id, quantize(e.transformation.to_a), children]
      end
      pts = if e.respond_to?(:vertices)
              e.vertices.map { |v| quantize(v.position.to_a) }.sort
            elsif e.is_a?(Sketchup::ConstructionPoint)
              quantize(e.position.to_a)
            else
              raise Fault, 'ARCH_CONFLICT'
            end
      [e.persistent_id, e.typename, pts, e.is_a?(Sketchup::Face) ? quantize(e.normal.to_a) : nil]
    end

    def digest(obj, record)
      ProjectFiles.digest(JSON.generate([record, fingerprint(obj)]))
    end

    def path(id)
      r = @rules.specs.fetch(id)
      [r['host'] && @objects.fetch(r['host']), @objects.fetch(id)].compact.map(&:persistent_id).join('.')
    end

    def evidence(ids)
      inspector = Occurrences.new(@m, {}, nil)
      ids.map { |id| inspector.describe_path(inspector.resolve(path(id))) }
    end

    def prepare_plan
      @rules = ArchitecturalRules.new(@previous, @params['elements'], @params['mode'])
      ids = @rules.affected
      @existing = ids & @previous.keys
      @previous.each do |id, r|
        @id = id
        obj = @objects.fetch(id)
        if @rules.opening?(r)
          assert_arch(obj.definition.instances.size <= 24, 'ARCH_LIMIT')
          @families[@rules.family(r)] = obj.definition
        else
          assert_arch([obj, @cores[id], @caps[id]].compact.all? { |g| g.definition.instances.size == 1 }, 'ARCH_CONFLICT')
        end
        next unless ids.include?(id)
        refs = [obj, @cores[id], @caps[id], @objects[r['host']]].compact
        assert_arch(refs.none?(&:locked?) && refs.all? { |e| !e.hidden? && visible_layer?(e.layer) }, 'ARCH_CONFLICT')
        validate_core(@caps[id]) if @caps[id] && @rules.regenerate.include?(id)
        validate_core(@cores.fetch(id)) if @cores[id] && @rules.regenerate.include?(id)
      end
      @rules.budget[:scanned_entities] = @count
      check(@count + @rules.regenerate.size * 448 <= 60_000 || @rules.regenerate.empty?, 'ARCH_LIMIT')
      @rules.budget[:new_elements] = (@rules.specs.keys - @previous.keys).size
      @rules.budget[:existing_paths] = @previous.size
      @before = evidence(@existing)
      { schema: SCHEMA, affected: ids, regenerate: @rules.regenerate, noop: ids.empty?,
        fitted_caps: @rules.facts.filter_map { |id,f| id if f[:seat] && @rules.regenerate.include?(id) },
        protected: @previous.keys - ids, paths: @objects.keys.to_h { |i| [i, path(i)] },
        dependencies: @rules.specs.transform_values { |s| s['host'] || s['level'] },
        parameters: @rules.specs, quantities: @rules.facts, complexity: @rules.budget,
        warnings: ['Only declared relationships checked. General intersections and clearance unresolved.'],
        registry: ProjectFiles.digest(JSON.generate(@index)) }
    end

    # Erasure is confined to unchanged raw geometry in a unique owned core.
    def validate_core(core)
      assert_arch(core.entities.all? do |e|
        (e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Edge) || e.is_a?(Sketchup::ConstructionPoint)) &&
          (!e.attribute_dictionaries || e.attribute_dictionaries.size.zero?) && !e.material && !e.hidden? && e.layer == @m.layers[0] &&
          (!e.is_a?(Sketchup::Edge) || (!e.soft? && !e.smooth?)) &&
          (!e.is_a?(Sketchup::Face) || (!e.back_material && !e.get_glued_instances.any?))
      end, 'ARCH_CONFLICT')
    end

    def visible_layer?(layer)
      while layer
        return false unless layer.visible?
        layer = layer.folder
      end
      true
    end

    def paint(kind)
      label = "TS Architecture #{kind}"
      @m.materials[label] || begin
        material = @m.materials.add(label)
        colors = { 'Glazing' => [65, 142, 170], 'Leaf' => [180, 114, 68], 'roof' => [67, 95, 114],
                   'slab' => [166, 170, 175], 'wall' => [228, 222, 206] }
        material.color = colors.fetch(kind, [111, 119, 125])
        material
      end
    end

    def update_object(r)
      f = @rules.facts.fetch(@id)
      obj = @objects[@id]
      fresh = !obj
      if @rules.opening?(r)
        obj ||= @objects.fetch(r['host']).entities.add_instance(family_definition(r), IDENTITY)
        obj.definition = family_definition(r) if !fresh && @rules.family(@previous[@id]) != @rules.family(r)
      else
        obj ||= @m.entities.add_group
        if fresh
          core = @cores[@id] = obj.entities.add_group
          core.name = "Body #{@id}"
          core.set_attribute(DICT, 'core', @id)
        end
        if @rules.regenerate.include?(@id)
          core = @cores.fetch(@id)
          unless fresh
            validate_core(core)
            core.entities.clear!
          end
          build_core(core, r, f)
          if f[:seat]
            if fresh
              cap = @caps[@id] = obj.entities.add_group
              cap.name = "Wall closures #{@id}"
              cap.set_attribute(DICT, 'cap', @id)
              cap.material = paint('wall')
              cap.layer = @m.layers.add('TS Architecture wall')
            else
              cap = @caps.fetch(@id)
              validate_core(cap)
              cap.entities.clear!
            end
            close_perimeter(cap, r, f)
          end
        end
      end
      @objects[@id] = obj
      if fresh
        obj.name = "#{@id} · #{r['name'] || r['kind']}"
        obj.layer = @m.layers.add("TS Architecture #{r['kind']}")
        assert_arch(visible_layer?(obj.layer), 'ARCH_CONFLICT')
        obj.material = paint(r['kind']) unless r['kind'] == 'level'
        obj.set_attribute(DICT, 'id', @id)
      end
      tr = placement(r, f)
      obj.transformation = tr unless obj.transformation.to_a == tr.to_a
      record = { owner: DICT, schema: SCHEMA, parameters: r, units: 'mm', parent: r['host'] || r['level'],
                 local_transform: tr.to_a, anchor_mm: mm(tr.origin), axes: [tr.xaxis, tr.yaxis, tr.zaxis].map(&:to_a) }
      obj.set_attribute(DICT, 'record', JSON.generate(record))
    end

    def execute
      @rules.affected.sort_by { |id| @rules.opening?(@rules.specs[id]) ? 1 : 0 }.each do |id|
        @id = id
        update_object(@rules.specs.fetch(id))
      end
      @objects.each do |id, obj|
        record = parse(obj.get_attribute(DICT, 'record'))
        @index[id] = { 'pid' => obj.persistent_id, 'digest' => digest(obj, record) }
      end
      @m.set_attribute(DICT, 'registry', JSON.generate(@index))
      report = inspect_model
      { action: 'architecture', changed: @rules.affected, after: evidence(@rules.affected), measurements: report,
        created_entities: (@rules.affected - @existing).map { |id| path(id) }, modified_entities: @existing.map { |id| path(id) } }
    end

    def inspect_model
      @rules ||= ArchitecturalRules.new(@previous)
      items = @rules.specs.map do |id, r|
        @id = id
        obj, f = @objects.fetch(id), @rules.facts.fetch(id)
        local = obj.transformation
        world = r['host'] ? @objects.fetch(r['host']).transformation * local : local
        placement(r, f).to_a.zip(local.to_a).each { |a, b| close!(a, b, 1e-6) }
        measured = measure(r, f, obj)
        measured.merge!(measure_seat(@cores[id], @caps.fetch(id), f)) if f[:seat]
        { id: id, kind: r['kind'], path: path(id), level: r['level'] || @rules.specs.dig(r['host'], 'level'),
          host: r['host'], parameters: r, definition_id: obj.definition.persistent_id.to_s,
          world_origin_mm: mm(world.origin), local_anchor_mm: mm(local.origin), world_x: world.xaxis.to_a,
          tag: obj.layer.name, material: obj.material&.name, measured: measured }
      end
      { schema: SCHEMA, assemblies: assembly_schedule(items), verified: true, units: %w[mm deg m2 m3], items: items,
        wall_volume_m3: items.select { |i| i[:kind] == 'wall' }.sum { |i| i[:measured][:volume_m3] },
        method: 'Native face loops, bounds, transforms and manifold volumes. Host totals exclude infill.' }
    end

    def measure(r, f, obj)
      return { elevation_mm: external(obj.transformation.origin.z) } if r['kind'] == 'level'
      if @rules.opening?(r)
        frame = obj.definition.entities.grep(Sketchup::Group).find { |g| g.name == 'Frame' }
        if r['frame']
          assert_arch(frame, 'ARCH_VERIFY')
          close!(external((obj.transformation * frame.bounds.corner(1)).distance(obj.transformation * frame.bounds.corner(0))), f[:width_mm])
          close!(external((obj.transformation * frame.bounds.corner(4)).distance(obj.transformation * frame.bounds.corner(0))), f[:height_mm])
        end
        # SketchUp transformation axes can be normalized. Measure actual transformed end points.
        tr = obj.transformation
        w, h = [[1000, 0, 0], [0, 0, 1000]].map { |p| external((tr * pt(p)).distance(tr.origin)) }
        close!(w, f[:width_mm])
        close!(h, f[:height_mm])
        return { width_mm: w, height_mm: h, frame: !!frame, center_mm: external(tr.origin.x) + w / 2,
                 sill_mm: external(tr.origin.z), head_mm: external(tr.origin.z) + h }
      end
      core = @cores.fetch(@id)
      assert_arch(core.definition.manifold?, 'ARCH_VERIFY')
      volume = external(core.volume, 'm', 3)
      close!(volume, f[:volume_m3], 1e-5)
      { volume_m3: volume, body_path: "#{path(@id)}.#{core.persistent_id}" }.merge(measure_body(core, r, f))
    end
  end
end
