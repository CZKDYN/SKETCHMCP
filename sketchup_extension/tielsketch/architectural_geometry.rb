# frozen_string_literal: true

module TielSketch
  module ArchitecturalGeometry
    include Geometry
    include AssemblyGeometry
    DICT = 'TielSketch.Architecture'.freeze
    T = Geom::Transformation if defined?(Geom::Transformation)

    def pt(a) = Geom::Point3d.new(a.map { |v| inches(v) })
    def mm(p) = p.to_a.map { |n| external(n) }
    def shift(*xyz) = T.translation(pt(xyz).to_a)
    def turn(a) = T.rotation(ORIGIN, Z_AXIS, a)
    def faces(g) = g.entities.grep(Sketchup::Face)
    def close!(a, b, tol = @tol) = assert_arch((a - b).abs <= tol, 'ARCH_VERIFY')

    def extrude(entities, boundary, holes, axis, extent)
      panel = entities.add_face(boundary.map { |p| pt(p) })
      assert_arch(panel, 'ARCH_VERIFY')
      holes.each do |ring|
        inner = entities.add_face(ring.map { |p| pt(p) })
        assert_arch(inner && inner != panel, 'ARCH_VERIFY')
        inner.erase!
      end
      assert_arch(panel.valid? && panel.loops.size == 1 + holes.size, 'ARCH_VERIFY')
      panel.reverse! if panel.normal.dot(axis).negative?
      panel.pushpull(inches(extent))
    end

    def quad(x, y, w, h)
      [[x, y], [x + w, y], [x + w, y + h], [x, y + h]]
    end

    def wall_shape(entities, f)
      edge = [[0, 0]]
      holes = []
      f[:cuts].sort_by { |c| c[:center_mm] }.each do |c|
        x = c[:center_mm] - c[:width_mm] / 2
        w, h = c.values_at(:width_mm, :height_mm)
        if c[:sill_mm].zero?
          edge.concat([[x, 0], [x, h], [x + w, h], [x + w, 0]])
        else
          holes << quad(x, c[:sill_mm], w, h)
        end
      end
      l, h = f.values_at(:length_mm, :height_mm)
      edge.concat([[l, 0], [l, h], [0, h]])
      front = ->(ring) { ring.map { |x, z| [x, 0, z] } }
      extrude(entities, front.call(edge), holes.map(&front), Y_AXIS, f[:thickness_mm])
    end

    def family_definition(r)
      key = @rules.family(r)
      @families[key] ||= begin
        d = @m.definitions.add("TS #{key}")
        if r['frame']
          frame = d.entities.add_group
          frame.name = 'Frame'
          border = quad(0, 0, 1000, 1000)
          inner = quad(50, 50, 900, 900)
          front = ->(ring) { ring.map { |x, z| [x, 0, z] } }
          extrude(frame.entities, front.call(border), [front.call(inner)], Y_AXIS, 50)
        end
        if r['panel']
          panel = d.entities.add_group
          panel.name = r['kind'] == 'window' ? 'Glazing' : 'Leaf'
          inset = r['frame'] ? 50 : 0
          ring = quad(inset, inset, 1000 - 2 * inset, 1000 - 2 * inset)
          extrude(panel.entities, ring.map { |x, z| [x, 20, z] }, [], Y_AXIS, 10)
          panel.material = paint(panel.name)
        end
        d.entities.add_cpoint(ORIGIN) if d.entities.size.zero?
        d
      end
    end

    def placement(r, f)
      return storey_frame(r, f[:elevation_mm]) if r['kind'] == 'level'
      if @rules.opening?(r)
        thick = @rules.facts.fetch(r['host'])[:thickness_mm]
        return shift(f[:center_mm] - f[:width_mm] / 2, (thick - 50) / 2.0, f[:sill_mm]) *
               T.scaling(f[:width_mm] / 1000.0, 1, f[:height_mm] / 1000.0)
      end
      z = @rules.facts.fetch(r['level'])[:elevation_mm]
      frame = storey_frame(@rules.specs.fetch(r['level']), z)
      unless r['kind'] == 'wall'
        i = f.fetch(:inset, 0)
        return frame * shift(*f[:origin], f.fetch(:base, 0)) * turn(f[:angle]) * shift(i, i, 0)
      end
      offset = { 'left' => 0, 'right' => -1, 'center' => -0.5 }.fetch(r['alignment'])
      frame * shift(*f[:origin], 0) * turn(f[:angle]) * shift(0, offset * f[:thickness_mm], 0)
    end

    def build_core(core, r, f)
      case r['kind']
      when 'slab', 'parapet', 'column', 'beam'
        outer = f[:outer] || quad(0, 0, f[:length_mm], f[:width_mm])
        flat = ->(ring) { ring.map { |p| p + [0] } }
        holes = f[:hole].to_a.empty? ? [] : [flat.call(f[:hole])]
        extrude(core.entities, flat.call(outer), holes, Z_AXIS, f[:height_mm])
      when 'stair'
        n, h, t = f.values_at(:risers, :rise_mm, :tread_mm)
        count = f[:bearing_mm].zero? ? n-1 : n
        edge = count.times.flat_map { |i| [[i*t, 0, i*h/n], [i*t, 0, (i+1)*h/n]] }
        end_x = f[:run_mm] + f[:bearing_mm]
        extrude(core.entities, edge + [[end_x, 0, count*h/n], [end_x, 0, 0]], [], Y_AXIS, f[:width_mm])
      when 'roof' then roof_shape(core.entities, f)
      when 'wall' then wall_shape(core.entities, f)
      when 'level' then core.entities.add_cpoint(ORIGIN)
      else assert_arch(false, 'ARCH_UNSUPPORTED')
      end
    end

    def roof_shape(entities, f)
      l, w, h, t = f.values_at(:length_mm, :width_mm, :rise_mm, :thickness_mm)
      a, b, c, d = border = quad(0, 0, l, w).map { |p| p + [0] }
      panels = [border]
      if h.positive?
        hip = f[:style] == 'hip'
        dx = hip ? w / 2 : 0
        u, v = [dx, w / 2, h], [l - dx, w / 2, h]
        panels = [[a, b, v, u], [d, u, v, c]]
        panels.concat([[a, u, d], [b, c, v]]) if hip
        border = [a, b, v, c, d, u] unless hip
      end
      down = ->((x, y, z)) { [x, y, z - t] }
      add = lambda do |ring, normal|
        face = entities.add_face(ring.map { |p| pt(p) })
        assert_arch(face, 'ARCH_VERIFY')
        face.reverse! if dot(face.normal.to_a, normal).negative?
      end
      panels.each do |panel|
        add.call(panel, Z)
        add.call(panel.map(&down), [0, 0, -1])
      end
      (border + [a]).each_cons(2) do |p, q|
        add.call([p, q, down.call(q), down.call(p)], cross(sub(q, p), Z))
      end
    end

    def measure_body(core, r, f)
      tr = @objects.fetch(@id).transformation * core.transformation
      fs = faces(core)
      points = fs.flat_map(&:vertices).uniq.map(&:position)
      world = points.map { |p| mm(tr * p) }
      size = points.map { |p| mm(p) }.transpose.map { |vs| vs.max - vs.min }
      result = { local_size_mm: size, world_bounds_mm: world.transpose.map(&:minmax).transpose }
      detail = case r['kind']
               when 'wall' then measure_wall(core, f)
               when 'roof' then measure_roof(fs, tr, f)
               when 'stair' then measure_stair(fs, f)
               when 'slab', 'parapet' then measure_slab(fs, f)
               else
                 size.zip(f.values_at(:length_mm, :width_mm, :height_mm)).each { |a, b| close!(a, b) }
                 vertical = r['kind'] == 'column'
                 { clear_length_mm: vertical ? size[2] : size[0],
                   section_mm: vertical ? size.take(2) : size.drop(1),
                   direction: (vertical ? tr.zaxis : tr.xaxis).to_a }
               end
      result.merge(detail)
    end

    def measure_slab(fs, f)
      caps = fs.select { |face| face.normal.z.abs > 0.999999 }
      hole = f[:hole]
      assert_arch(caps.size == 2, 'ARCH_VERIFY')
      caps.each do |face|
        close!(external(face.area, 'm', 2), f[:plan_m2], 1e-5)
        assert_arch(face.loops.size == (hole.empty? ? 1 : 2), 'ARCH_VERIFY')
        next if hole.empty?
        center = hole.transpose.map { |vals| vals.sum / 4 }
        z = external(face.vertices.first.position.z)
        assert_arch(face.classify_point(pt(center + [z])) == Sketchup::Face::PointOutside, 'ARCH_VERIFY')
      end
      (hole + hole.take(1)).each_cons(2) do |a, b|
        corners = [a, b].product([0, f[:height_mm]]).map { |p, z| p + [z] }
        assert_arch(fs.any? { |face| matches?(face, corners) }, 'ARCH_VERIFY')
      end
      { plan_m2: external(caps.first.area, 'm', 2), through_holes: caps.first.loops.size - 1 }
    end

    def matches?(face, corners)
      face.vertices.size == corners.size && corners.all? do |p|
        face.vertices.any? { |v| norm(sub(mm(v.position), p)) <= @tol }
      end
    end

    def measure_stair(fs, f)
      risers = fs.select { |face| face.normal.x < -0.99999 }.map do |face|
        x, y, z = face.vertices.map { |v| mm(v.position) }.transpose
        close!(y.max - y.min, f[:width_mm])
        [x.min, z.min, z.max]
      end.sort
      n = f[:risers]
      flush = f[:bearing_mm].zero?
      assert_arch(risers.size == (flush ? n-1 : n), 'ARCH_VERIFY')
      risers.each_with_index do |(x, bottom, top), i|
        close!(x, i * f[:tread_mm])
        close!(bottom, i * f[:rise_mm] / n)
        close!(top, (i + 1) * f[:rise_mm] / n)
      end
      if flush
        # The nose of the receiving slab supplies the last rise, without
        # a bearing block that would occupy the landing solid.
        treads = fs.select { |face| face.normal.z > 0.99999 }
        assert_arch(treads.size == n-1, 'ARCH_VERIFY')
        finish = treads.flat_map(&:vertices).map { |v| external(v.position.x) }.max
        close!(finish, f[:run_mm])
        return { body_risers: n-1, treads: treads.size, run_mm: finish, elevations_mm: risers.map(&:last),
                 final_rise_by: 'receiving slab', body_rise_mm: risers.last.last }
      end
      { risers: risers.size, treads: risers.size - 1, run_mm: risers.last.first - risers.first.first,
        elevations_mm: risers.map(&:last), rise_mm: risers.last.last - risers.first[1] }
    end

    def measure_roof(fs, tr, f)
      fs.flat_map(&:edges).uniq.each do |edge|
        pair = edge.faces
        assert_arch(pair.size == 2 && edge.reversed_in?(pair.first) != edge.reversed_in?(pair.last), 'ARCH_VERIFY')
      end
      planes = fs.select { |face| face.normal.z > 1e-7 }.map do |face|
        normal = face.normal.transform(tr).normalize
        slope = Math.acos(normal.z.clamp(-1, 1)) * 180 / Math::PI
        close!(slope, f[:pitch_deg], 1e-5)
        area = external(face.area(tr), 'm', 2)
        { boundary_mm: face.outer_loop.vertices.map { |v| mm(tr * v.position) },
          normal: normal.to_a, pitch_deg: slope, area_m2: area, projected_m2: area * normal.z }
      end
      assert_arch(planes.size == { 'flat' => 1, 'gable' => 2, 'hip' => 4 }.fetch(f[:style]), 'ARCH_VERIFY')
      points = planes.flat_map { |p| p[:boundary_mm] }.uniq
      low, high = points.map(&:last).minmax
      ridge = f[:style] == 'flat' ? [] : points.select { |p| (p.last - high).abs < @tol }
      span = ridge.empty? ? 0 : norm(sub(ridge.first, ridge.last))
      top = planes.sum { |p| p[:area_m2] }
      projected = planes.sum { |p| p[:projected_m2] }
      close!(high - low, f[:rise_mm])
      close!(low, external(tr.origin.z))
      close!(span, f[:ridge_mm])
      close!(top, f[:top_m2], 1e-5)
      close!(projected, f[:projected_m2], 1e-5)
      { planes: planes, eave_mm: low, underside_eave_mm: fs.flat_map(&:vertices).map { |v| external((tr * v.position).z) }.min,
        high_mm: high, ridge_mm: span, ridge_endpoints_mm: ridge, top_m2: top, projected_m2: projected }
    end

    def measure_wall(core, f)
      fs = faces(core)
      sides = [0, f[:thickness_mm]].map do |y|
        found = fs.select { |face| face.vertices.all? { |v| (external(v.position.y) - y).abs < 0.001 } }
        assert_arch(found.size == 1, 'ARCH_VERIFY')
        found.first
      end
      areas = sides.map { |face| external(face.area, 'm', 2) }
      areas.each { |a| close!(a, f[:net_m2], 1e-5) }
      voids = f[:cuts].map do |c|
        x, w, z, h = c.values_at(:center_mm, :width_mm, :sill_mm, :height_mm)
        left, right = x - w / 2, x + w / 2
        sides.zip([0, f[:thickness_mm]]).each do |face, y|
          assert_arch(face.classify_point(pt([x, y, z + h / 2])) == Sketchup::Face::PointOutside, 'ARCH_VERIFY')
        end
        expected = [[[left, z], [left, z + h]], [[right, z], [right, z + h]], [[left, z + h], [right, z + h]]]
        expected << [[left, z], [right, z]] if z.positive?
        reveals = expected.map do |ends|
          vertices = ends.product([0, f[:thickness_mm]]).map { |(u, v), y| [u, y, v] }
          match = fs.find { |face| matches?(face, vertices) }
          assert_arch(match, 'ARCH_VERIFY')
          match
        end
        corners = reveals.take(2).flat_map { |face| face.vertices.map { |v| mm(v.position) } }
        dims = corners.transpose.map { |a| a.max - a.min }
        { id: c[:id], width_mm: dims[0], depth_mm: dims[1], height_mm: dims[2], reveals: reveals.size,
          center_mm: corners.sum(&:first) / 8, sill_mm: corners.map(&:last).min, head_mm: corners.map(&:last).max,
          through: true, world_corners_mm: corners.map { |v| mm(@objects.fetch(@id).transformation * core.transformation * pt(v)) } }
      end
      { exterior_m2: areas.first, voids: voids }
    end
  end
end
