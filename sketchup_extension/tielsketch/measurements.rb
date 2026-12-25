# frozen_string_literal: true

module TielSketch
  module Measurements
    include Geometry

    def consistent?(face)
      face.edges.all? do |e|
        pair = e.faces
        pair.size == 2 && e.reversed_in?(pair.first) != e.reversed_in?(pair.last)
      end
    end

    def walk(item, t, depth = 0, &block)
      visit
      check(depth < 32 && @visited <= 60_000, 'LIMIT')
      if container?(item)
        item.definition.entities.each { |child| walk(child, t * item.transformation, depth + 1, &block) }
      else
        yield(item, t)
      end
    end

    def dims(box)
      return [0.0] * 3 unless box.valid?
      sub(xyz(box.max), xyz(box.min))
    end

    # Use actual vertices, not eight transformed corners of a rotated definition box.
    def extent(items)
      obj = items.last
      box = Geom::BoundingBox.new
      own = Geom::BoundingBox.new
      tr = world(items)
      inverse = tr.inverse
      area = 0.0
      raw_tagged = faces = edges = 0
      walk(obj, world(items[0...-1])) do |part, t|
        points = case part
                 when Sketchup::Face
                   faces += 1
                   area += part.area(t)
                   raw_tagged += 1 unless part.layer == @m.layers[0]
                   part.vertices.map(&:position)
                 when Sketchup::Edge
                   edges += 1
                   raw_tagged += 1 unless part.layer == @m.layers[0]
                   part.vertices.map(&:position)
                 when Sketchup::ConstructionPoint then [part.position]
                 else []
                 end
        points.each do |pt|
          p = t * pt
          box.add(p)
          own.add(inverse * p)
        end
      end
      model_dims = dims(own)
      { world: bounds(box), definition_mm: model_dims,
        local_mm: model_dims.zip(axes(tr)).map { |n, axis| n * norm(axis) },
        origin_mm: xyz(tr.origin), mirrored: det(tr).negative?, surface_m2: external(area, 'm', 2),
        faces: faces, edges: edges, tagged_raw: raw_tagged }
    end

    def describe(items)
      obj = items.last
      result = extent(items)
      if container?(obj)
        solid = obj.definition.manifold? && result[:faces] >= 4
        result[:solid] = solid
        if solid
          parent = world(items[0...-1])
          volume = external(obj.volume.to_f, 'm', 3) * det(parent).abs
          check(volume.positive? && volume.finite?, 'NOT_SOLID')
          result[:volume_m3] = volume
        end
        if @detail || @action == 'validate_geometry'
          faces = obj.definition.entities.grep(Sketchup::Face)
          result[:face_paths] = faces.take(256).map { |face| path(items + [face]) }
          result[:consistent_winding] = faces.all? { |f| consistent?(f) } if solid
          result[:definition] = text(obj.definition.name)
          result[:instances] = obj.definition.instances.length
          result[:material] = obj.material&.name
          result[:tag] = obj.layer.name
        end
      end
      if @a['expected_mm']
        report = verify(@a['expected_mm'], result[:local_mm], @a.fetch('tolerance_mm', 0.1))
        check(@reading || report[:within_tolerance], 'DIMENSION_MISMATCH')
        result[:verification] = report
      end
      result
    end

    def face_info(items)
      f = items.last
      t = world(items)
      loops = ([f.outer_loop] + (f.loops - [f.outer_loop])).map do |loop|
        loop.vertices.map { |v| xyz(t * v.position) }
      end
      check(loops.sum(&:length) <= 1000, 'LIMIT')
      a, b, c = axes(t)
      x, y, z = f.normal.to_a
      # Cofactor columns divided by determinant implement inverse transpose.
      n = unit([mul(cross(b, c), x), mul(cross(c, a), y), mul(cross(a, b), z)].transpose.map(&:sum))
      n = mul(n, -1) if det(t).negative?
      perimeter = loops.sum { |loop| loop.zip(loop.rotate).sum { |u, v| norm(sub(u, v)) } }
      area = external(f.area(t), 'm', 2)
      info = { area_m2: area, projected_xy_m2: area * n[2].abs, normal: n, openings: loops.size - 1,
               slope_deg: Math.acos([n[2].abs, 1.0].min) * 180 / Math::PI, perimeter_mm: perimeter }
      info[:loops_mm] = loops if @detail || @action == 'get_face_vertices'
      info
    end

    def compare_boxes(items)
      a, b = [items, resolve(@a['other'])].map { |obj| extent(obj)[:world] }
      check(!a[:empty] && !b[:empty])
      separation = 3.times.map { |i| [0.0, a[:min][i] - b[:max][i], b[:min][i] - a[:max][i]].max }
      gap = norm(separation)
      { method: 'world_aabb_lower_bound', boxes_overlap_or_touch: gap.zero?, confirmed_intersection: gap.zero? ? nil : false,
        clearance_at_least_mm: gap, minimum_proven: @a['clearance_mm'] && gap >= @a['clearance_mm'] }
    end

    def measurement
      if %w[measure_distance measure_angle].include?(@action)
        basis = frame(@a['target'] ? target : [])
        if @action == 'measure_distance'
          a, b = %w[start end].map { |k| basis * at(coord(@a[k])) }
          return { distance_mm: external(a.distance(b)), start_mm: xyz(a), end_mm: xyz(b) }
        end
        a, b = %w[vector_a vector_b].map { |k| vector(@a[k]).transform(basis) }
        return { angle_deg: a.angle_between(b) * 180 / Math::PI }
      end
      items = target
      obj = items.last
      return compare_boxes(items) if %w[check_intersections check_clearance].include?(@action)
      if %w[measure_face_area get_face_vertices get_face_normal measure_perimeter measure_slope].include?(@action)
        check(obj.is_a?(Sketchup::Face), 'EDIT_CONTEXT')
      end
      data = describe(items)
      data.merge!(face_info(items)) if obj.is_a?(Sketchup::Face)
      if obj.is_a?(Sketchup::Edge)
        data[:vertices_mm] = obj.vertices.map { |v| xyz(world(items) * v.position) }
      end
      check(data[:solid], 'NOT_SOLID') if @action == 'measure_volume'
      { instance_path: path(items), measurements: data }
    end
  end
end
