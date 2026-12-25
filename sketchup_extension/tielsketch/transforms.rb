# frozen_string_literal: true

module TielSketch
  module Transforms
    include Geometry

    def translation(v) = Geom::Transformation.translation(v)
    def rotation(p, n, a) = Geom::Transformation.rotation(p, n, a)
    def scaling(p, v) = Geom::Transformation.scaling(p, *v)

    def container_target(items)
      check(container?(items.last), 'EDIT_CONTEXT')
      det(world(items))
      items
    end

    def targets
      list = @a['targets'].map { |ref| container_target(resolve(ref)) }
      check(list.map(&:last).uniq.size == list.length)
      check(list.none? { |items| (items[0...-1] & list.map(&:last)).any? }, 'EDIT_CONTEXT')
      list
    end

    def duplicate(items)
      e = items.last
      check(e.is_a?(Sketchup::ComponentInstance), 'EDIT_CONTEXT') if @action == 'create_component_instance'
      parent = items[0...-1]
      if e.is_a?(Sketchup::Group)
        copy = e.copy
      else
        copy = children(parent).add_instance(e.definition, e.transformation)
        copy.layer, copy.material, copy.hidden = e.layer, e.material, e.hidden?
        read_attributes(e).each { |k, v| copy.set_attribute(DICT, k, v) }
      end
      copy.make_unique if @a['independent']
      copy.name = @a.fetch('name', e.name)
      parent + [copy]
    end

    def apply(items, delta, copy: false)
      original = world(items)
      desired = delta * original
      det(desired)
      check(desired.to_a.all?(&:finite?) && desired.origin.to_a.all? { |x| x.to_f.abs <= 1e8 }, 'BAD_TRANSFORM')
      items = duplicate(items) if copy
      parent = world(items[0...-1])
      e = items.last
      e.transformation = parent.inverse * desired
      actual = world(items)
      check(actual.to_a.zip(desired.to_a).all? { |u, v| (u - v).abs <= 1e-6 }, 'BAD_TRANSFORM')
      result = describe(items)
      { instance_path: register(items, created: copy), previous_mm: xyz(original.origin), updated_mm: xyz(actual.origin),
        applied_world_inches: delta.to_a, measurements: result, validation: { passed: true } }
    end

    def delta(items)
      original = world(items)
      basis = frame(items)
      det(basis)
      pivot = @a['pivot'] ? coord(@a['pivot']) : (basis.inverse * original.origin).to_a
      if @action == 'resize_entity'
        dims = extent(items)[:local_mm]
        check(dims.min > 0, 'BAD_TRANSFORM')
        desired = coord(@a['dimensions']).map { |x| x * 25.4 }
        @a = @a.merge('expected_mm' => desired)
        factors = desired.zip(dims).map { |v, d| v / d }
        return original * scaling(coord(@a.fetch('pivot', ZERO)), factors) * original.inverse
      end
      change = ident
      if @action == 'mirror_entity'
        z = unit(@a['normal'])
        y = unit(cross(z, z[0].abs > 0.99 ? Y : X))
        plane = Geom::Transformation.axes(pivot, cross(y, z), y, z)
        change = plane * scaling(ZERO, [1, 1, -1]) * plane.inverse
      end
      if @a['factors']
        v = @a['factors']
        change = scaling(pivot, v.is_a?(Array) ? v : [v] * 3)
      end
      if @a['angle']
        change = rotation(pivot, unit(@a.fetch('axis', Z)), angle(@a['angle'])) * change
      end
      if @a['offset']
        change = translation(coord(@a['offset'])) * change
      elsif @a['position']
        change = translation(sub(coord(@a['position']), (basis.inverse * original.origin).to_a.map(&:to_f)))
      end
      basis * change * basis.inverse
    end

    def array_action(items)
      basis = frame(items)
      det(basis)
      count = @a['quantity'] || @a['rows'] * @a['columns']
      check(count.between?(2, 100))
      case @action
      when 'create_linear_array'
        step = mul(unit(@a['direction']), length(@a['spacing']))
      when 'create_rectangular_array'
        u, v = unit(@a.fetch('column_axis', X)), unit(@a.fetch('row_axis', Y))
        check(dot(u, v).abs < 1e-8)
        col, row = mul(u, length(@a['column_spacing'])), mul(v, length(@a['row_spacing']))
      when 'create_radial_array'
        center, axis = coord(@a['center']), unit(@a['axis'])
        source = (basis.inverse * world(items).origin).to_a.map(&:to_f)
        radial = sub(source, center)
        check(dot(radial, axis).abs < 1e-6 && (norm(radial) - radius).abs < 1e-6, 'RADIUS_MISMATCH')
        arc = @a.key?('angle') ? angle(@a['angle']) : TAU
        check(arc.abs.between?(1e-8, TAU + 1e-10))
        increment = arc / ((arc.abs - TAU).abs < 1e-10 ? count : count - 1)
        check(2 * radius * Math.sin(increment.abs / 2) >= MIN)
      end
      changes = (1...count).map do |i|
        tr = if step
               translation(mul(step, i))
             elsif col
               r, c = i.divmod(@a['columns'])
               translation(mul(col, c)) * translation(mul(row, r))
             else
               spin = rotation(center, axis, increment * i)
               @a.fetch('orient', true) ? spin : translation((spin * at(source)) - at(source))
             end
        apply(items, basis * tr * basis.inverse, copy: true)
      end
      { count: count, changes: changes, increment_deg: increment && increment * 180 / Math::PI }
    end

    def arrange(list)
      axis = %w[x y z].index(@a['axis_index'])
      info = list.map do |items|
        b = extent(items)[:world]
        [items, b[:min][axis], b[:max][axis], b[:center][axis]]
      end
      if @action == 'align_entities'
        k = %w[min max center].index(@a['edge']) + 1
        offsets = info.map { |x| [x[0], info.first[k] - x[k]] }
      else
        info.sort_by!(&:last)
        total = info.last[2] - info.first[1]
        widths = info.map { |x| x[2] - x[1] }
        total = length(@a['length']) * 25.4 if @a['distribution'] == 'overall'
        gap = @a['distribution'] == 'gap' ? length(@a['gap']) * 25.4 : (total - widths.sum) / (list.size - 1)
        centers = @a['distribution'] == 'centers'
        check(centers || gap >= -1e-6)
        cursor = info.first[1]
        offsets = info.each_with_index.map do |x, i|
          shift = centers ? info.first[3] + i * (info.last[3] - info.first[3]) / (list.size - 1) - x[3] : cursor - x[1]
          cursor += widths[i] + gap
          [x[0], shift]
        end
      end
      { changes: offsets.map { |items, mm| apply(items, translation(mul([X, Y, Z][axis], inches(mm)))) } }
    end

    def transform_action
      return arrange(targets) if %w[align_entities distribute_entities].include?(@action)
      if @action == 'transform_entities'
        return { changes: targets.map { |items| apply(items, delta(items)) } }
      end
      items = container_target(target)
      return array_action(items) if @action.end_with?('_array')
      apply(items, delta(items), copy: %w[copy_entity create_component_instance].include?(@action))
    end
  end
end
