# frozen_string_literal: true

module TielSketch
  module Primitives
    include Geometry
    SOLIDS = %w[create_box create_cylinder create_cone create_sphere create_prism create_extrusion
                create_pipe create_hollow_box create_sweep].freeze

    def face!(points, normal = nil)
      face = @entities.add_face(points)
      check(face && face.valid? && face.area > 0)
      face.reverse! if normal && dot(face.normal.to_a, normal).negative?
      check(dot(face.normal.to_a, normal).positive?) if normal
      face
    end

    def rect(w, d, t = 0)
      [[t, t, 0], [w - t, t, 0], [w - t, d - t, 0], [t, d - t, 0]]
    end

    def ring(r, h = 0)
      segments.times.map do |i|
        a = TAU * i / segments
        [r * Math.cos(a), r * Math.sin(a), h]
      end
    end

    def lathe(lower, upper)
      segments.times do |i|
        j = (i + 1) % segments
        points = [lower[i], lower[j], upper[j], upper[i]].uniq
        face!(points, cross(sub(points[1], points[0]), sub(points.last, points[0])))
      end
    end

    def sphere
      n = (segments / 2.0).ceil
      check(n >= 3)
      lower = Array.new(segments, [0, 0, -radius])
      (1..n).each do |i|
        a = Math::PI * (i.to_f / n - 0.5)
        upper = if i == n
                  Array.new(segments, [0, 0, radius])
                else
                  ring(radius * Math.cos(a), radius * Math.sin(a))
                end
        lathe(lower, upper)
        lower = upper
      end
    end

    def cone(h)
      top = length(@a.fetch('top_radius', 0))
      check(top.zero? || top >= MIN)
      lower = ring(radius)
      upper = top.zero? ? Array.new(segments, [0, 0, h]) : ring(top, h)
      face!(lower, [0, 0, -1])
      lathe(lower, upper)
      face!(upper, Z) unless top.zero?
    end

    def tube(outline, opening, h)
      face!(outline, Z)
      inside = @entities.add_face(opening) || @entities.grep(Sketchup::Face).find { |f| f.loops.size == 1 }
      check(inside && inside.valid? && inside.loops.size == 1)
      inside.erase!
      annulus = @entities.grep(Sketchup::Face).first
      check(annulus && annulus.loops.size == 2)
      annulus.reverse! if annulus.normal.z < 0
      annulus.pushpull(h)
    end

    def build
      w, d, h, t, l = %w[width depth height thickness length].map { |k| length(@a.fetch(k, 0)) }
      case @action
      when 'create_point' then check(@entities.add_cpoint(ZERO))
      when 'create_line' then check(@entities.add_line(coord(@a['start']), coord(@a['end'])))
      when 'create_polyline'
        vertices = pts
        vertices << vertices.first if @a['closed']
        check(@entities.add_edges(vertices).length == vertices.length - 1)
      when 'create_arc'
        from = angle(@a.fetch('start_angle', 0))
        check(@entities.add_arc(ZERO, X, Z, radius, from, from + angle(@a['angle']), segments).length == segments)
      when 'create_circle', 'create_cylinder'
        edges = @entities.add_circle(ZERO, Z, radius, segments)
        check(edges.size == segments)
        if @a['face'] || h.positive?
          face = face!(edges, Z)
          face.pushpull(h) if h.positive?
        end
      when 'create_rectangle', 'create_box'
        face = face!(rect(w, d), Z)
        face.pushpull(h) if h.positive?
      when 'create_polygon', 'create_face', 'create_prism', 'create_extrusion'
        vertices = @a['points'] ? pts : ring(radius)
        n = polygon(vertices)
        # Preserve ordered winding, including concave first corners.
        winding = vertices.rotate.zip(vertices).sum { |q, p| dot(cross(p, q), n) }
        face = face!(vertices, winding.positive? ? n : mul(n, -1))
        face.pushpull(@a['distance'] ? length(@a['distance']) : h) if @a['distance'] || h.positive?
      when 'create_cone' then cone(h)
      when 'create_sphere' then sphere
      when 'create_pipe' then tube(ring(radius), ring(radius - t), l)
      when 'create_hollow_box' then tube(rect(w, h), rect(w, h, t), l)
      when 'create_sweep'
        edges = @entities.add_edges(pts)
        face = face!(pts('profile'))
        check(face.followme(edges))
        edges.each { |e| e.erase! if e.valid? && e.faces.empty? }
      end
    end

    def primitive
      return push_pull if @action == 'push_pull_face'
      items = new_container
      group = items.last
      @entities = group.entities
      build
      group.definition.invalidate_bounds
      check(@entities.length.positive?)
      faces = @entities.grep(Sketchup::Face)
      check(faces.size == 1) if %w[create_rectangle create_polygon create_face].include?(@action) || @a['face']
      solid = SOLIDS.include?(@action)
      if solid
        check(faces.size >= 4 && group.definition.manifold? && faces.first.all_connected.size == @entities.size,
              'NOT_SOLID')
        check(faces.all? { |face| consistent?(face) }, 'ORIENTATION')
      end
      data = describe(items)
      verify_primitive(data)
      { instance_path: register(items, created: true), measurements: data, validation: { passed: true, solid_required: solid } }
    end

    def verify_primitive(data)
      target = case @action
               when 'create_box' then %w[width depth height]
               when 'create_rectangle' then %w[width depth]
               when 'create_hollow_box' then %w[width height length]
               end
      dims = data[:definition_mm]
      if target
        check(verify(target.map { |k| length(@a[k]) * 25.4 }, dims.first(target.length), 0.001)[:within_tolerance],
              'DIMENSION_MISMATCH')
      elsif %w[create_pipe create_cylinder create_cone].include?(@action)
        check((dims.last - length(@a['length'] || @a['height']) * 25.4).abs <= 0.001, 'DIMENSION_MISMATCH')
      end
    end

    def push_pull
      items = target
      face = items.pop
      check(face.is_a?(Sketchup::Face) && !items.empty?, 'EDIT_CONTEXT')
      group = items.last
      check(group.definition.manifold? || children(items).grep(Sketchup::Face).length == 1, 'NOT_SOLID')
      face.pushpull(length(@a['distance']))
      group.definition.invalidate_bounds
      native_faces = children(items).grep(Sketchup::Face)
      check(group.definition.manifold? && native_faces.size >= 4, 'NOT_SOLID')
      check(native_faces.all? { |f| consistent?(f) }, 'ORIENTATION')
      { instance_path: register(items), measurements: describe(items) }
    end
  end
end
