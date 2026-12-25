# frozen_string_literal: true

module TielSketch
  # All related members share the level's rigid XY frame. Values here are mm.
  module AssemblyRules
    def check_assemblies
      @layouts = {}
      @specs.each do |id, r|
        next unless r['layout']
        @id = id
        plan = r['layout']
        valid(plan.is_a?(Hash) && plan.keys.sort == %w[building origin partition passage perimeter rooms rotation_deg])
        valid(plan['rooms'].is_a?(Array) && plan['rooms'].size == 2 && plan['rooms'].uniq.size == 2 &&
              plan['rooms'].all? { |name| text?(name) })
        valid(plan['perimeter'].is_a?(Array) && plan['perimeter'].size == 4)
        keys = plan['perimeter'] + plan.values_at('partition', 'passage')
        valid(keys.uniq.size == 6 && (keys + [plan['building']]).all? { |key| key.is_a?(String) && KEY_NAME.match?(key) })
        valid(coord(plan['rotation_deg']).abs <= 360)
        point(plan['origin'])
        walls = keys.take(5).map do |key|
          wall = @specs[key]
          valid(wall && wall['kind'] == 'wall' && wall['level'] == id && wall['alignment'] == 'left')
          wall
        end
        south, _, north, _, divider = walls
        l, w = south['end'][0], north['start'][1]
        t, h = south.values_at('thickness', 'height')
        y, d = divider['start'][1], divider['thickness']
        valid([l, w].min > 2*t && y > t && y+d < w-t)
        corners = [[[0,0],[l,0]], [[l,t],[l,w-t]], [[l,w],[0,w]], [[0,w-t],[0,t]], [[t,y],[l-t,y]]]
        walls.zip(corners).each_with_index do |(wall, pair), i|
          valid(wall.values_at('start','end') == pair && wall['height'] == h && (i == 4 || wall['thickness'] == t))
        end
        door = @specs[plan['passage']]
        valid(door && door['kind'] == 'door' && door['host'] == divider['id'] &&
              !door['panel'] && !door['frame'] && door['center'] == 'midpoint')
        @layouts[id] = { length: l, width: w, head: h, thickness: t, y: y, divider: d, plan: plan }
      end
      fitted = {}
      @specs.each do |id, r|
        @id = id
        a = @layouts[r['level']]
        if r.key?('fitted')
          valid(r['fitted'] == true && a && !fitted[r['level']])
          fitted[r['level']] = id
          valid(%w[gable hip].include?(r['style']), 'ARCH_UNSUPPORTED')
          valid(r['origin'] == [0,0] && r['rotation_deg'].zero? &&
                r.values_at('length','width') == a.values_at(:length,:width))
          slope = Math.tan(radians(r['pitch_deg']))
          seat = r['eave'] - r['thickness'] + slope * r['overhang']
          valid((seat - a[:head]).abs <= 0.001 && slope*a[:thickness] >= 1)
          @facts[id][:seat] = a.slice(:length,:width,:head,:thickness).merge(slope: slope, walls: a[:plan]['perimeter'])
        elsif r['kind'] == 'slab' && a
          l,w = a.values_at(:length,:width)
          valid(r['footprint'] == [[0,0],[l,0],[l,w],[0,w]])
          validate_landing(r, a) if r.key?('landing_for')
        elsif r.key?('landing_for')
          valid(false)
        end
      end
    end

    KEY_NAME = /\A[A-Za-z][A-Za-z0-9_-]{0,31}\z/

    def validate_landing(r, a)
      flight = @specs[r['landing_for']]
      valid(flight && flight['kind'] == 'stair' && flight['landing'] == 'slab_edge' &&
            flight['rotation_deg'].zero? && !r['hole'].empty?)
      other = @layouts[flight['level']]
      valid(other && other[:plan].slice('building','origin','rotation_deg') ==
            a[:plan].slice('building','origin','rotation_deg') && other.slice(:length,:width,:thickness) == a.slice(:length,:width,:thickness))
      rise = @specs[r['level']]['elevation'] - @specs[flight['level']]['elevation']
      valid((rise-flight['rise']).abs <= 0.001 && (rise-other[:head]-r['thickness']).abs <= 0.001 &&
            r['thickness'] >= rise.to_f / flight['risers'])
      x,y = flight['origin']
      x2 = x + @facts.fetch(flight['id'])[:run_mm]
      (left,right),(bottom,top) = r['hole'].transpose.map(&:minmax)
      t = a[:thickness]
      valid(left < x && (right-x2).abs < 0.001 && bottom < y && top > y+flight['width'] &&
            bottom > [a,other].map { |v| v[:y]+v[:divider] }.max && top < a[:width]-t &&
            left > t && x2+1000 <= a[:length]-t)
    end
  end

  module AssemblyGeometry
    include Geometry
    def storey_frame(r, z)
      layout = r['layout']
      return shift(0,0,z) unless layout
      shift(*layout['origin'], z) * turn(radians(layout['rotation_deg']))
    end

    # Closed ring. A gable has two concave top faces and triangular ends.
    # Four mitered top strips meet only along hip seams in the hip variant.
    def close_perimeter(cap, r, f)
      l,w,t,k = f[:seat].values_at(:length,:width,:thickness,:slope)
      m, over = w/2.0, r['overhang']
      base = f[:seat][:head]-r['eave']
      cap.transformation = shift(over,over,base)
      es = cap.entities
      add = lambda do |pts, normal|
        face = es.add_face(pts.map { |p| pt(p) })
        assert_arch(face, 'ARCH_VERIFY')
        face.reverse! if dot(face.normal.to_a, normal).negative?
        face
      end
      outside = quad(0,0,l,w).map { |p| p+[0] }
      inside = quad(t,t,l-2*t,w-2*t).map { |p| p+[0] }
      bottom = add.call(outside, [0,0,-1])
      add.call(inside, Z).erase!
      assert_arch(bottom.valid? && bottom.loops.size == 2, 'ARCH_VERIFY')
      raised = inside.map { |x,y,_| [x,y,t*k] }
      gable = r['style'] == 'gable'
      if gable
        low = [[0,0,0],[l,0,0],[l,m,m*k],[l-t,m,m*k],raised[1],raised[0],[t,m,m*k],[0,m,m*k]]
        add.call(low, Z)
        add.call(low.map { |x,y,z| [x,w-y,z] }, Z)
        [0,l].each do |x|
          add.call([[x,0,0],[x,w,0],[x,m,m*k]], [x.zero? ? -1 : 1,0,0])
        end
      else
        4.times do |i|
          j=(i+1)%4
          add.call([outside[i],outside[j],raised[j],raised[i]],Z)
        end
      end
      4.times do |i|
        j=(i+1)%4
        ring=[inside[i],inside[j],raised[j]]
        ring << [inside[i][0],m,m*k] if gable && i.odd?
        ring << raised[i]
        add.call(ring, cross(Z, sub(inside[j],inside[i])))
      end
    end

    def assembly_schedule(items)
      rows = items.to_h { |row| [row[:id], row] }
      @rules.layouts.map do |level, a|
        plan = a[:plan]
        inverse = @objects.fetch(level).transformation.inverse
        rect = lambda do |id|
          core = @cores.fetch(id)
          tr = inverse * @objects.fetch(id).transformation * core.transformation
          faces(core).flat_map(&:vertices).map { |v| mm(tr * v.position) }.transpose.map(&:minmax)
        end
        south, east, north, west = plan['perimeter'].map { |id| rect.call(id) }
        part = rect.call(plan['partition'])
        clear = east[0].first - west[0].last
        depths = [part[1].first - south[1].last, north[1].first - part[1].last]
        close!(clear, a[:length]-2*a[:thickness])
        close!(north[1].first-south[1].last, a[:width]-2*a[:thickness])
        plan['perimeter'].each do |id|
          close!(rows.fetch(id)[:measured][:local_size_mm].last, a[:head])
        end
        passage = rows.fetch(plan['partition'])[:measured][:voids].find { |cut| cut[:id] == plan['passage'] }
        assert_arch(passage && passage[:through], 'ARCH_VERIFY')
        result = { building: plan['building'], level: level, clear_mm: [clear,north[1].first-south[1].last],
                   passage: passage[:id], rooms: [] }
        void = 0
        @rules.specs.each do |key, slab|
          next unless slab['level'] == level
          # Compare actual extents in the wall datum, independently of placement().
          if slab['fitted'] || slab['kind'] == 'slab'
            over = slab.fetch('overhang', 0)
            x, y, heights = rect.call(key)
            close!(x.first, -over)
            close!(y.first, -over)
            close!(x.last, a[:length]+over)
            close!(y.last, a[:width]+over)
            close!(heights.first, slab.fetch('eave', 0)-slab['thickness'])
          end
          next unless slab['kind'] == 'slab'
          if slab['landing_for']
            stair = rows.fetch(slab['landing_for'])
            body = rect.call(stair[:id])
            rise = rows[level][:measured][:elevation_mm]-rows[stair[:level]][:measured][:elevation_mm]
            top = rows[key][:measured]
            x, y = stair[:parameters]['origin']
            close!(body[0].first, x)
            close!(body[1].first, y)
            close!(body[1].last, y+stair[:parameters]['width'])
            close!(body[0].last, slab['hole'].map(&:first).max)
            close!(body[2].last, -rise/stair[:parameters]['risers'])
            close!(rect.call(key)[2].last,0)
            void = a[:length]*a[:width]/1e6 - top[:plan_m2]
            result[:flight] = { id: stair[:id], landing: key, risers: stair[:measured][:body_risers]+1,
                                total_rise_mm: rise, slab_opening_m2: void, last_riser_mm: -body[2].last }
          elsif !slab['hole'].empty?
            result[:area_warning] = 'Additional opening not deducted'
          end
        end
        plan['rooms'].each_with_index do |name,i|
          result[:rooms] << { name: name, net_floor_m2: clear*depths[i]/1e6 - (i.zero? ? 0 : void) }
        end
        result
      end
    end

    def measure_seat(core, cap, f)
      l,w,t = f[:seat].values_at(:length,:width,:thickness)
      assert_arch(cap.definition.manifold?, 'ARCH_VERIFY')
      top = faces(cap).select { |face| face.normal.z > 1e-6 }
      bottom = faces(cap).select { |face| face.normal.z < -0.99999 }
      assert_arch(bottom.size == 1 && bottom.first.loops.size == 2 && top.size == (f[:style]=='hip' ? 4 : 2), 'ARCH_VERIFY')
      footprint = (l*w-(l-2*t)*(w-2*t))/1e6
      close!(external(bottom.first.area,'m',2),footprint,1e-5)
      close!(top.sum { |face| external(face.area,'m',2)*face.normal.z },footprint,1e-5)
      planes = faces(core).select { |face| face.normal.z < -1e-6 }
      tr = core.transformation.inverse * cap.transformation
      top.each do |face|
        match = planes.find do |under|
          face.normal.dot(under.normal) < -0.999999 && face.vertices.all? do |vertex|
            p = tr * vertex.position
            external(p.distance_to_plane(under.plane)).abs <= @tol &&
              [Sketchup::Face::PointInside, Sketchup::Face::PointOnEdge, Sketchup::Face::PointOnVertex].include?(under.classify_point(p.project_to_plane(under.plane)))
          end
        end
        assert_arch(match, 'ARCH_VERIFY')
      end
      { cap_path: "#{path(@id)}.#{cap.persistent_id}", cap_volume_m3: external(cap.volume,'m',3),
        cap_projection_m2: footprint, seat_walls: f[:seat][:walls], contact_planes: top.size }
    end
  end
end
