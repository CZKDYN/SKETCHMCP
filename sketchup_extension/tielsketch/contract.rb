# frozen_string_literal: true

module TielSketch
  module Contract
    include Geometry
    TABLE = JSON.parse(File.read(File.join(__dir__, 'contract.json'))).freeze
    BATCH = 'execute_modeling_batch'
    READS = %w[measure_geometry inspect_properties get_operation_status].freeze
    WRITES = (TABLE.values.map { |v| v['tool'] }.uniq - READS + [BATCH, 'save_test_model']).freeze
    SINGLE = %w[delete_entity clear_selection select_entities].freeze
    BIND = %w[model_id session_id revision operation_id].freeze
    ALIAS = /\A[a-zA-Z][a-zA-Z0-9_]{0,31}\z/
    ENUM = { 'unit' => MM.keys, 'angle_unit' => %w[deg rad], 'space' => %w[world local parent active],
             'distribution' => %w[centers equal_gaps gap overall], 'edge' => %w[min max center],
             'side' => %w[front back both], 'axis_index' => %w[x y z] }.freeze

    def valid_text(v) = v.is_a?(String) && v.size.between?(1, 128) && !v.strip.empty? && !v.match?(/[[:cntrl:]]/)

    def valid_field(k, v)
      return ENUM[k].include?(v) if ENUM.key?(k)
      case k
      when 'target', 'other', 'parent'
        v.is_a?(String) && (Dispatcher::PATH.match?(v) || (v.start_with?('$') && @declared.include?(v)))
      when 'targets'
        v.is_a?(Array) && v.size.between?(1, 100) && v.uniq == v && v.all? { |r| valid_field('target', r) }
      when 'alias' then v.is_a?(String) && ALIAS.match?(v) && !@declared.include?('$' + v)
      when 'name', 'material', 'tag', 'folder' then valid_text(v)
      when 'attributes'
        v.is_a?(Hash) && v.size.between?(1, 32) && v.all? do |key, val|
          valid_text(key) && (valid_text(val) || [true, false].include?(val) || number(val))
        end
      when 'color'
        (v.is_a?(String) && /\A#[a-fA-F0-9]{6}\z/.match?(v)) ||
          (v.is_a?(Array) && v.size == 3 && v.all? { |n| n.is_a?(Integer) && n.between?(0, 255) })
      when 'opacity' then number(v).between?(0, 1)
      when 'segments' then v.is_a?(Integer) && v.between?(3, 192)
      when 'quantity', 'rows', 'columns' then v.is_a?(Integer) && v.between?(1, 100)
      when 'face', 'orient', 'closed', 'visible', 'independent', 'detail' then [true, false].include?(v)
      when 'profile', 'points'
        v.is_a?(Array) && v.size.between?(2, 128) && v.all? { |pt| valid_field('origin', pt) }
      when 'origin', 'start', 'end', 'center', 'pivot', 'position', 'offset', 'dimensions', 'expected_mm'
        v.is_a?(Array) && v.size == 3 && v.all? { |x| number(x) }
      when 'normal', 'axis', 'direction', 'x_axis', 'row_axis', 'column_axis', 'vector_a', 'vector_b' then unit(v)
      when 'factors'
        (!v.is_a?(Array) || v.size == 3) && Array(v).all? { |x| number(x).between?(1e-6, 1e6) }
      when 'tolerance_mm', 'clearance_mm', 'gap', 'top_radius' then number(v) >= 0
      when 'rotation', 'start_angle', 'angle', 'distance' then number(v)
      else number(v).positive?
      end
    end

    def length(n) = inches(n, @a.fetch('unit', 'mm'))
    def angle(n) = radians(n, @a.fetch('angle_unit', 'deg'))
    def coord(pt) = pt.map { |x| length(x) }
    def pts(key = 'points') = @a.fetch(key).map { |pt| coord(pt) }
    def segments = @a.fetch('segments', @action == 'create_sphere' ? 24 : 48)
    def radius = length(@a['radius'] || @a.fetch('diameter') / 2.0)

    def validate_shape
      %w[width depth height radius diameter thickness length spacing row_spacing column_spacing].each do |k|
        check(length(@a[k]).between?(MIN, 1e7)) if @a.key?(k)
      end
      check(length(@a['distance']).abs >= MIN) if @a.key?('distance')
      case @action
      when 'create_pipe'
        check(radius - length(@a['thickness']) >= MIN)
      when 'create_hollow_box'
        check(length([@a['width'], @a['height']].min - 2 * @a['thickness']) >= MIN)
      when 'create_arc'
        check(angle(@a['angle']).between?(1e-6, TAU - 1e-6))
      when 'create_circle', 'create_cylinder'
        check(@a.key?('radius') ^ @a.key?('diameter'))
      when 'create_line'
        chain([coord(@a['start']), coord(@a['end'])])
      when 'create_polygon'
        check(@a.key?('points') ^ @a.key?('radius'))
        polygon(pts) if @a['points']
      when 'create_face', 'create_prism', 'create_extrusion' then polygon(pts)
      when 'create_polyline' then chain(pts, @a['closed'])
      when 'create_sweep'
        chain(pts)
        n = polygon(pts('profile'))
        check(dot(unit(sub(pts[1], pts[0])), n).abs > 0.9999999)
        check(dot(n, sub(pts('profile')[0], pts[0])).abs < 1e-6)
      when 'move_entity' then check(@a.key?('position') ^ @a.key?('offset'))
      when 'resize_entity' then check(coord(@a['dimensions']).min >= MIN)
      when 'transform_entities' then check(@a['offset'] || @a['angle'] || @a['factors'])
      when 'distribute_entities'
        check(@a['targets'].size >= 3)
        check(@a['gap']) if @a['distribution'] == 'gap'
        check(@a['length']) if @a['distribution'] == 'overall'
      end
      if @action == 'create_sphere'
        check(segments >= 6 && segments.even?)
        check(2 * radius * Math.sin(TAU / segments) * Math.sin(Math::PI / segments) >= MIN)
      end
      if @a['diameter'] || @a['radius']
        check(2 * radius * Math.sin((@action == 'create_arc' ? angle(@a['angle']) : TAU) / (2 * segments)) >= MIN)
      end
    end

    def prepare(command)
      @batch = command == BATCH
      @reading = READS.include?(command)
      if @batch
        check(@params['atomic'] == true && @params['operations'].is_a?(Array) &&
              @params['operations'].size.between?(1, 100), 'INVALID_ARGUMENT')
        @steps = @params['operations']
      else
        @steps = [@params.reject { |k, _| BIND.include?(k) || k == 'detail' }]
      end
      @declared = []
      cost = count = 0
      @steps.each do |a|
        check(a.is_a?(Hash), 'INVALID_ARGUMENT')
        @a, @action = a, a['action']
        spec = TABLE[@action]
        check(spec && (@batch ? !SINGLE.include?(@action) && WRITES.include?(spec['tool']) : spec['tool'] == command),
              'UNSUPPORTED')
        keys = spec['fields']
        allowed = keys.map { |k| k.delete_suffix('?') } + %w[action angle_unit unit]
        allowed << 'alias' if @batch
        check((keys.reject { |k| k.end_with?('?') } - a.keys).empty? && (a.keys - allowed).empty?, 'INVALID_ARGUMENT')
        a.each { |k, v| check(valid_field(k, v), 'INVALID_ARGUMENT') unless k == 'action' }
        validate_shape
        @declared << '$' + a['alias'] if a['alias']
        count += a['quantity'] || a.fetch('rows', 1) * a.fetch('columns', 1) || 1
        count += a.fetch('targets', []).size
        cost += case @action
                when 'create_sphere' then segments**2 / 2
                when 'create_sweep' then a['profile'].size * a['points'].size
                else (a['radius'] || a['diameter']) ? segments * 2 : 1
                end
        check(count <= 201 && cost <= 2400, 'LIMIT')
        check(a.fetch('rows', 1) * a.fetch('columns', 1) <= 100, 'LIMIT')
      end
    end
  end
end
