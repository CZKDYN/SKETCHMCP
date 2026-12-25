# frozen_string_literal: true

module TielSketch
  module Verification
    include Geometry

    def verification
      check(!@m.active_path, 'EDIT_CONTEXT')
      checks = @params['checks']
      check((@params.keys - %w[model_id revision checks]).empty? && checks.is_a?(Array) &&
            checks.length.between?(1, 48), 'INVALID_ARGUMENT')
      @facts = {}
      rows = checks.map do |c|
        check(c.is_a?(Hash) && (c.keys - %w[property path other axis expected tolerance]).empty?, 'INVALID_ARGUMENT')
        key, expected, tol = c.values_at('property', 'expected', 'tolerance')
        check(number(tol).between?(0, 1e6), 'INVALID_ARGUMENT')
        check([c['path'], c['other']].compact.all? { |v| v.is_a?(String) && Dispatcher::PATH.match?(v) }, 'INVALID_ARGUMENT')
        axis = %w[x y z].index(c['axis'])
        check(axis, 'INVALID_ARGUMENT')
        begin
          actual = observed(key, c['path'], c['other'], axis)
          status = agreement(key, expected, actual, tol)
          { property: key, path: c['path'], other: c['other'], actual: actual, expected: expected, tolerance: tol,
            status: status, evidence: status == 'UNVERIFIED' ? 'UNVERIFIED' : 'GEOMETRICALLY VERIFIED',
            method: key == 'clearance_mm' ? 'world_aabb_lower_bound' : 'native_readback' }
        rescue Fault => e
          raise unless e.message == 'ENTITY_NOT_FOUND'
          { property: key, path: c['path'], expected: expected, status: 'UNVERIFIED',
            evidence: 'UNVERIFIED', reason: e.message }
        end
      end
      { checks: rows, satisfied: rows.all? { |r| r[:status] == 'PASS' } }
    end

    def agreement(key, expected, actual, tol)
      return 'UNVERIFIED' if actual.nil?
      if key == 'clearance_mm'
        return actual >= number(expected) ? 'PASS' : 'UNVERIFIED'
      end
      pass = if actual.is_a?(Array)
               check(expected.is_a?(Array) && actual.length == expected.length, 'INVALID_ARGUMENT')
               sub(actual, expected.map { |n| number(n) }).all? { |x| x.abs <= tol }
             elsif actual.is_a?(Numeric)
               (actual - number(expected)).abs <= (key.end_with?('_count') ? 0 : tol)
             else
               actual == expected
             end
      pass ? 'PASS' : 'FAIL'
    end

    def observed(key, id, other, axis)
      items = id ? resolve(id) : []
      obj = items.last
      case key
      when 'entity_count', 'component_count'
        check(!obj || container?(obj), 'EDIT_CONTEXT')
        entities = children(items)
        return entities.length if key == 'entity_count'
        return entities.count { |e| visit; e.is_a?(Sketchup::ComponentInstance) }
      when 'model_bounds_mm'
        b = bounds(@m.bounds)
        return b[:empty] ? nil : b[:min] + b[:max]
      end
      check(obj, 'INVALID_ARGUMENT')
      case key
      when 'orientation_x' then unit(axes(world(items)).first)
      when 'position_mm' then xyz(world(items).origin)
      when 'dimensions_mm' then (@facts[id] ||= extent(items))[:local_mm]
      when 'material' then obj.material&.name || ''
      when 'color'
        mat = items.reverse.find(&:material)&.material
        mat && format('#%02X%02X%02X', *mat.color.to_a.first(3))
      when 'visible' then items.all? { |e| visible_item?(e) }
      when 'tag' then obj.layer.name
      when 'solid' then container?(obj) && obj.definition.manifold?
      when 'spacing_mm', 'alignment_mm'
        v = sub(xyz(world(items).origin), xyz(world(resolve(other)).origin))
        key == 'spacing_mm' ? norm(v) : v[axis].abs
      when 'clearance_mm' then compare_boxes_for(items, other)
      else raise Fault, 'INVALID_ARGUMENT'
      end
    end

    def compare_boxes_for(items, other)
      check(other, 'INVALID_ARGUMENT')
      @a = { 'other' => other }
      compare_boxes(items)[:clearance_at_least_mm]
    end
  end
end
