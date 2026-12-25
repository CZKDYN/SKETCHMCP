# frozen_string_literal: true

module TielSketch
  # No host access. Arithmetic and limits are checked again on the native side.
  class ArchitecturalRules
    include Geometry
    include AssemblyRules
    KEY = /\A[A-Za-z][A-Za-z0-9_-]{0,31}\z/
    OPENINGS = %w[window door].freeze
    FIELDS = {
      'level' => %w[name elevation],
      'slab' => %w[level footprint hole thickness],
      'column' => %w[level origin rotation_deg width depth height],
      'beam' => %w[level start end width height base],
      'roof' => %w[level origin rotation_deg width length style pitch_deg eave thickness overhang],
      'parapet' => %w[level origin rotation_deg width length base thickness height],
      'stair' => %w[level origin rotation_deg width rise risers tread landing],
      'wall' => %w[level start end thickness height alignment],
      'window' => %w[host center width height sill frame panel],
      'door' => %w[host center width height sill frame panel]
    }.freeze
    attr_reader :layouts, :specs, :facts, :changed, :affected, :regenerate, :budget

    def initialize(old, edits = [], mode = 'read')
      @specs = old.dup
      @changed, @regenerate, @facts = [], [], {}
      valid(%w[create update read].include?(mode) && edits.is_a?(Array) && edits.size <= 12)
      valid(edits.empty? == (mode == 'read'))
      seen = {}
      edits.each do |r|
        valid(r.is_a?(Hash) && KEY.match?(r['id'].to_s))
        @id = r['id']
        previous = old[@id]
        valid(!seen[@id] && (mode == 'create' ? !previous : previous && previous['kind'] == r['kind']), 'ARCH_CONFLICT')
        seen[@id] = true
        if previous
          %w[level host fitted landing_for layout].each { |link| valid(previous[link] == r[link], 'ARCH_UNSUPPORTED') }
        end
        next if previous == r
        @specs[@id] = r
        @changed << @id
        @regenerate << @id unless previous && previous.except('note') == r.except('note')
      end
      valid(@specs.size <= 36, 'ARCH_LIMIT')
      @specs.each do |id, r|
        @id = id
        fields = FIELDS[r['kind']]
        valid(fields, 'ARCH_UNSUPPORTED')
        fields = fields + ['riser_height'] if r['kind'] == 'stair' && r.key?('riser_height')
        extra = { 'level'=>'layout', 'roof'=>'fitted', 'slab'=>'landing_for' }[r['kind']]
        fields = fields + [extra] if extra && r.key?(extra)
        valid(!r.key?('layout') || r['layout'].is_a?(Hash))
        valid(KEY.match?(id) && r['id'] == id && (fields - r.keys).empty? &&
              (r.keys - fields - %w[id kind note]).empty?)
        valid(text?(r['note'])) if r.key?('note')
        %w[level host].each do |k|
          next unless r.key?(k)
          valid(r[k].is_a?(String) && @specs.dig(r[k], 'kind') == (k == 'level' ? 'level' : 'wall'))
        end
      end
      @specs.each do |id, r|
        @id = id
        @facts[id] = facts_for(r) unless opening?(r)
      end
      @specs.each do |id, r|
        next unless opening?(r)
        @id = id
        wall = @facts.fetch(r['host'])
        x = r['center'] == 'midpoint' ? wall[:length_mm] / 2.0 : coord(r['center'])
        w, h, z = length(r['width']), length(r['height']), coord(r['sill'])
        valid([true, false].include?(r['frame']) && [true, false].include?(r['panel']))
        valid(w >= 20 && h >= 20 && (r['kind'] == 'door' ? z.zero? : z >= 1))
        valid(x - w / 2 >= 1 && x + w / 2 <= wall[:length_mm] - 1 && z + h <= wall[:height_mm] - 1)
        valid(wall[:thickness_mm] >= 50)
        wall[:cuts].each do |cut|
          valid((x - cut[:center_mm]).abs >= (w + cut[:width_mm]) / 2 + 1)
        end
        cut = { id: id, center_mm: x, width_mm: w, height_mm: h, sill_mm: z, area_m2: w * h / 1e6 }
        wall[:cuts] << cut
        wall[:net_m2] -= cut[:area_m2]
        wall[:volume_m3] = wall[:net_m2] * wall[:thickness_mm] / 1000
        @facts[id] = cut
      end
      check_assemblies
      dependencies(old)
    end

    def valid(condition, code = 'ARCH_INVALID')
      return if condition
      raise Fault, (@id && KEY.match?(@id.to_s) ? "#{code}|#{@id}" : code)
    end

    def text?(s) = s.is_a?(String) && s.size.between?(1, 128) && !s.match?(/[[:cntrl:]]/)
    def opening?(r) = OPENINGS.include?(r['kind'])

    def coord(n)
      valid(n.is_a?(Numeric) && n.finite? && n.abs <= 1e6)
      n.to_f
    end

    def length(n)
      v = coord(n)
      valid(v.between?(1, 100_000))
      v
    end

    def point(p)
      valid(p.is_a?(Array) && p.size == 2)
      p.map { |v| coord(v) }
    end

    def segment(r)
      a, b = point(r['start']), point(r['end'])
      dx, dy = b.zip(a).map { |u, v| u - v }
      [a, length(Math.hypot(dx, dy)), Math.atan2(dy, dx)]
    end

    def facts_for(r)
      case r['kind']
      when 'level'
        valid(text?(r['name']))
        { elevation_mm: coord(r['elevation']) }
      when 'wall'
        a, span, angle = segment(r)
        h, t = length(r['height']), length(r['thickness'])
        valid(%w[left right center].include?(r['alignment']))
        { origin: a, angle: angle, length_mm: span, height_mm: h, thickness_mm: t, cuts: [],
          gross_m2: span * h / 1e6, net_m2: span * h / 1e6, volume_m3: span * h * t / 1e9 }
      when 'slab'
        outer, inner = ring(r['footprint']), r['hole']
        valid(inner.is_a?(Array))
        inner = ring(inner, true) unless inner.empty?
        validate_hole(outer, inner) unless inner.empty?
        slab(outer, inner, length(r['thickness']))
      when 'beam'
        a, span, angle = segment(r)
        box(span, length(r['width']), length(r['height'])).merge(origin: a, angle: angle, base: coord(r['base']))
      else
        angle = coord(r['rotation_deg'])
        valid(angle.abs <= 360)
        positioned(r, length(r['width'])).merge(origin: point(r['origin']), angle: radians(angle))
      end
    end

    def edges(loop) = (loop + [loop.first]).each_cons(2)
    def area(loop) = edges(loop).sum { |(x, y), (u, v)| x * v - y * u } / 2.0

    def ring(points, hole = false)
      valid(points.is_a?(Array) && points.size.between?(3, 32))
      points = points.map { |p| point(p) }
      polygon(points.map { |x, y| [inches(x), inches(y), 0] })
      valid((hole ? -1 : 1) * area(points) >= 1)
      points
    rescue Fault
      valid(false)
    end

    def validate_hole(outer, inner)
      xs, ys = inner.transpose.map(&:minmax)
      valid(inner.sort == xs.product(ys).sort && inner.size == 4, 'ARCH_UNSUPPORTED')
      x, y = inner.first
      crossings = edges(outer).count { |(a, b), (c, d)| (b > y) != (d > y) && x < a + (y - b) * (c - a) / (d - b) }
      valid(crossings.odd?)
      # Separating axes of the segment and the rectangular hole, 1 mm margin.
      edges(outer).each do |a, b|
        dx, dy = sub(b, a)
        valid([[1, 0], [0, 1], unit([-dy, dx, 0]).take(2)].any? do |axis|
          low, high = inner.map { |p| dot(p, axis) }.minmax
          u, v = [a, b].map { |p| dot(p, axis) }.minmax
          u >= high + 1 || v <= low - 1
        end)
      end
    end

    def slab(outer, inner, h)
      net = (area(outer) + (inner.empty? ? 0 : area(inner))) / 1e6
      { origin: [0, 0], angle: 0, base: -h, outer: outer, hole: inner, height_mm: h,
        plan_m2: net, volume_m3: net * h / 1000 }
    end

    def box(l, w, h)
      { length_mm: l, width_mm: w, height_mm: h, volume_m3: l * w * h / 1e9 }
    end

    def positioned(r, w)
      case r['kind']
      when 'column'
        box(w, length(r['depth']), length(r['height']))
      when 'parapet'
        l, t = length(r['length']), length(r['thickness'])
        valid([w, l].min >= 2 * t + 1)
        slab([[0, 0], [l, 0], [l, w], [0, w]], [[t, t], [t, w-t], [l-t, w-t], [l-t, t]],
             length(r['height'])).merge(base: coord(r['base']))
      when 'stair'
        n, rise, tread = r['risers'], length(r['rise']), length(r['tread'])
        valid(n.is_a?(Integer) && n.between?(2, 24) && %w[next_level slab_edge].include?(r['landing']))
        valid(rise / n >= 1 && (!r.key?('riser_height') || (length(r['riser_height']) * n - rise).abs < 1e-6))
        run = length((n - 1) * tread)
        bearing = r['landing'] == 'slab_edge' ? 0 : 50
        { risers: n, rise_mm: rise, tread_mm: tread, run_mm: run, width_mm: w, bearing_mm: bearing,
          volume_m3: (run / 2 + bearing) * rise * w / 1e9 }
      when 'roof'
        roof(r, w)
      else valid(false, 'ARCH_UNSUPPORTED')
      end
    end

    def roof(r, width)
      style, pitch, over = r['style'], coord(r['pitch_deg']), coord(r['overhang'])
      valid(%w[flat hip gable].include?(style), 'ARCH_UNSUPPORTED')
      valid(over.between?(0, 10_000) && (style == 'flat' ? pitch.zero? : pitch.between?(1, 75)))
      l, w, t = length(r['length']) + 2 * over, width + 2 * over, length(r['thickness'])
      valid(style != 'hip' || l - w >= 1, 'ARCH_UNSUPPORTED')
      run, slope = w / 2, radians(pitch)
      rise = run * Math.tan(slope)
      valid(style == 'flat' || rise >= 1)
      { length_mm: l, width_mm: w, thickness_mm: t, base: coord(r['eave']), inset: -over,
        style: style, rise_mm: rise, run_mm: run, pitch_deg: pitch, projected_m2: l * w / 1e6,
        top_m2: l * w / 1e6 / Math.cos(slope), volume_m3: l * w * t / 1e9,
        ridge_mm: style == 'flat' ? 0 : l - (style == 'hip' ? w : 0) }
    end

    def dependencies(old)
      changes = @regenerate.dup
      @specs.each do |id, r|
        next unless opening?(r) && changes.include?(id)
        @regenerate << r['host'] if !old[id] || old[id].except('note', 'panel', 'frame') != r.except('note', 'panel', 'frame')
      end
      @regenerate.uniq!
      moving = @specs.filter_map { |id, r| id if changes.include?(r['level']) }
      hosts = moving + changes
      children = @specs.filter_map { |id, r| id if hosts.include?(r['host']) }
      @affected = (@changed + @regenerate + moving + children).uniq
      @id = @affected.last
      # The protected-neighbor cap gates mutations only. A read or a proven
      # no-op must still be able to describe the full 36-record registry.
      unless @affected.empty?
        valid(@affected.size <= 12 && (@specs.keys - @affected).size <= 24, 'ARCH_LIMIT')
      end
      groups = @specs.values.select { |e| opening?(e) }.group_by { |e| family(e) }
      groups.each_value { |g| valid(g.size <= 24, 'ARCH_LIMIT') }
      bodies = @specs.size - groups.values.sum(&:size)
      definitions = 2 * bodies + groups.values.sum { |g| 1 + g.first.values_at('panel', 'frame').count(true) }
      expanded = bodies * 2 + groups.values.sum { |g| g.size * (1 + g.first.values_at('panel', 'frame').count(true)) }
      caps = @specs.values.count { |e| e['fitted'] }
      @budget = { definitions: definitions + caps, expanded_instances: expanded + caps, paths: @affected.size,
                  targets: @affected.size, protected: @specs.size - @affected.size,
                  elements: @specs.size, opening_families: groups.size,
                  instances_per_family: groups.transform_values(&:size),
                  face_upper_bound: @specs.size * 112, edge_upper_bound: @specs.size * 336 }
    end

    def family(r) = [r['kind'], r['frame'], r['panel']].join('-')
  end
end
