# frozen_string_literal: true

module TielSketch
  # Bounded, forward-only traversal. The stack stores collection indices, never
  # an iterator suspended across Ruby dispatch fibers. The dispatcher owns it.
  class Audit < ModelInspector
    attr_reader :cursor, :session
    MAX_VISITS = 2_000_000
    Frame = Struct.new(:list, :index, :path, :tr, :hidden, :locked, :first, :material)

    def self.validate(p)
      bad = -> { raise Fault, 'INVALID_ARGUMENT' }
      bad.call unless %w[model_id session_id].all? { |k| p[k].is_a?(String) && Dispatcher::SAFE_ID.match?(p[k]) }
      bad.call unless p['revision'].is_a?(Integer) && p['revision'] >= 0
      bad.call unless (p.keys - %w[model_id revision session_id action cursor limit branch selection region_mm faces min_area_m2]).empty?
      bad.call unless p['limit'].is_a?(Integer) && p['limit'].between?(1, 100)
      bad.call unless %w[start next cancel].include?(p['action']) && %w[none planes all].include?(p['faces'])
      bad.call unless [true, false].include?(p['selection'])
      bad.call unless p['min_area_m2'].is_a?(Numeric) && p['min_area_m2'].between?(0, 1e10)
      if p['action'] == 'start'
        bad.call if p.key?('cursor')
      else
        bad.call unless p['cursor'].is_a?(String) && Dispatcher::SAFE_ID.match?(p['cursor'])
        bad.call if p['branch'] || p['selection'] || p['region_mm'] || p['faces'] != 'none' || !p['min_area_m2'].zero?
      end
      if p.key?('branch')
        bad.call unless !p['selection'] && p['branch'].is_a?(String) && Dispatcher::PATH.match?(p['branch'])
      end
      if p.key?('region_mm')
        r = p['region_mm']
        bad.call unless r.is_a?(Array) && r.size == 2 &&
          r.all? { |v| v.is_a?(Array) && v.size == 3 && v.all? { |n| n.is_a?(Numeric) && n.abs <= 1e12 } } &&
          r.transpose.all? { |a,b| a <= b }
      end
    end

    def initialize(model, p)
      super(model, p)
      @session = p['session_id']
      @branch = p['branch']&.split('.')
      @region = p['region_mm']
      @counts = Hash.new(0)
      @definitions = {}
      @scope = nil
      if p['selection']
        raise Fault, 'LIMIT' if model.selection.size > 1000
        @scope = model.selection.to_a.to_h { |e| [e, true] }
      end
      @stack = [Frame.new(model.entities, 0, [], Geom::Transformation.new, false, false, true, nil)]
      @catalog = (@branch || @scope || @region) ? nil : 0
      @start = [model.path, model.modified?, model.pages.selected_page&.name]
    end

    def check!
      raise Fault, 'EDIT_CONTEXT' if @m.active_path
      raise Fault, 'STALE_REVISION' unless @start == [@m.path, @m.modified?, @m.pages.selected_page&.name]
    end

    def page(limit, &guard)
      check!
      rows = []
      bytes = 0
      tick = TielSketch.now
      @skips = []
      before = @visited
      until @stack.empty? || rows.length >= limit || @visited-before >= 8000 || bytes >= 160_000 || @visited >= MAX_VISITS
        if TielSketch.now - tick >= 0.006
          guard.call
          check!
          tick = TielSketch.now
        end
        @visited += 1
        row = advance
        next unless row
        bytes += JSON.generate(row).bytesize
        rows << row
      end
      exhausted = @visited >= MAX_VISITS && !@stack.empty?
      @cursor = (@stack.empty? || exhausted) ? nil : SecureRandom.hex(16)
      raise Fault, 'ENTITY_NOT_FOUND' if @stack.empty? && @branch && !@matched
      { traversal: 1, items: rows, cursor: @cursor, complete: @stack.empty? && @counts[:skipped].zero?,
        limited: exhausted, visited: @visited, counts: @counts.dup, skipped: @skips,
        units: units, active_scene: text(@m.pages.selected_page&.name), stored: @m.definitions.size,
        north: 'UNKNOWN', audit_only: Dispatcher::AUDIT_ONLY }
    end

    def omit(path, reason)
      @counts[:skipped] += 1
      @skips << { path: path, reason: reason } if @skips.size < 64
      nil
    end

    def outside?(box)
      @region && !box[:empty] && 3.times.any? { |i| box[:max][i] < @region[0][i] || box[:min][i] > @region[1][i] }
    end

    def advance
      if @catalog
        if @catalog < @m.definitions.size
          d = @m.definitions[@catalog]
          @catalog += 1
          return { kind: 'definition', id: pid(d), name: text(d.name), group: d.group?, image: d.image? }
        end
        @catalog = nil
      end
      fr = @stack.last
      if fr.index >= fr.list.size
        @stack.pop
        return
      end
      e = fr.list[fr.index]
      fr.index += 1
      depth = fr.path.size
      return if depth.zero? && @scope && !@scope[e]
      if @branch && depth < @branch.size
        return unless pid(e) == @branch[depth]
        @matched = true if depth+1 == @branch.size
      end
      group = e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
      face = e.is_a?(Sketchup::Face)
      edge = e.is_a?(Sketchup::Edge)
      box = bounds(e.bounds, fr.tr) if group || @region
      return if box && outside?(box)
      type = group ? :instances : (face ? :faces : (edge ? :edges : :other))
      @counts[type] += 1
      if group
        @counts[e.is_a?(Sketchup::Group) ? :groups : :components] += 1
      end
      @counts["unique_#{type}"] += 1 if fr.first
      @counts["loose_#{type}"] += 1 if depth.zero? && (face || edge)
      return unless group || (face && @params['faces'] != 'none')
      id = pid(e)
      path = (fr.path + [id]).join('.')
      return omit(path, 'identity/depth') unless id && depth < 32
      layer = e.layer
      invisible = fr.hidden || e.hidden? || !layer.visible?
      folder = layer.respond_to?(:folder) && layer.folder
      32.times do
        break unless folder
        invisible ||= !folder.visible?
        folder = folder.respond_to?(:folder) && folder.folder
      end
      mat = text(e.material&.name) || fr.material
      row = { path: path, tag: text(layer.name), material: mat, hidden: invisible, own_hidden: e.hidden?,
              locked: fr.locked || (group && e.locked?) }
      return surface(e, fr.tr, row) unless group
      d = e.definition
      first = !@definitions.key?(d)
      @definitions[d] = true
      @counts[:reachable] = @definitions.size
      @counts[:depth] = [@counts[:depth], depth+1].max
      tr = fr.tr * e.transformation
      @stack << Frame.new(d.entities, 0, fr.path + [id], tr, invisible, row[:locked], first, mat)
      row.merge(kind: 'instance', type: e.typename, name: text(e.name), definition: text(d.name),
                definition_id: pid(d), bounds: box, local: bounds(d.bounds), origin_mm: xyz(tr.origin),
                local_axes: e.transformation.to_a.each_slice(4).take(3).map { |v| v.take(3) },
                axes: tr.to_a.each_slice(4).take(3).map { |v| v.take(3) })
    end

    def surface(e, tr, row)
      return omit(row[:path], 'vertex budget') if e.edges.size > 256
      size = e.area(tr) * 0.0254**2
      return if size < @params['min_area_m2']
      loops = [e.outer_loop, *(e.loops - [e.outer_loop])]
      rings = loops.map { |ring| ring.vertices.map { |v| xyz(tr * v.position) } }
      # Newell vector from transformed vertices handles mirrored and anisotropic bases.
      n = [0.0,0.0,0.0]
      outer = rings.first
      outer.each_with_index do |a,i|
        b = outer[(i+1)%outer.size]
        3.times do |k|
          x,y = (k+1)%3,(k+2)%3
          n[k] += (a[x]-b[x])*(a[y]+b[y])
        end
      end
      norm = Math.sqrt(n.sum { |v| v*v })
      return omit(row[:path], 'degenerate') if norm < 1e-8
      normal = n.map { |v| v/norm }
      return if @params['faces'] == 'planes' && normal.last.abs < 0.5
      row.merge(kind: 'face', area_m2: size, rings_mm: rings, normal: normal,
                tilt_deg: Math.acos(normal.last.abs.clamp(0,1))*180/Math::PI)
    end
  end
end
