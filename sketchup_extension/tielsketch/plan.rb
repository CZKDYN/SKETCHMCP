# frozen_string_literal: true

module TielSketch
  class ChangePlan < Occurrences
    ALLOWED = %w[move_entity rotate_entity resize_entity copy_entity apply_material assign_tag
                 rename_entity update_entity_attributes push_pull_face].freeze
    TRANSFORM = %w[move_entity rotate_entity resize_entity copy_entity].freeze
    attr_reader :preview, :before, :targets

    def prepare_plan
      check(!@m.active_path, 'EDIT_CONTEXT')
      @a = @params.fetch('operation').dup
      @action = @a.fetch('action')
      check(ALLOWED.include?(@action) && @a.fetch('unit', 'mm') == 'mm' &&
            @a.fetch('angle_unit', 'deg') == 'deg', 'UNSUPPORTED')
      @command = TABLE.fetch(@action).fetch('tool')
      Engine.new(@m, @a).prepare(@command)
      primary = resolve(@a['target'])
      check(fingerprint(primary) == @params['fingerprint'], 'STALE_PLAN')
      check(!restricted(primary), restricted(primary) || 'UNSUPPORTED')
      @face = @action == 'push_pull_face'
      if @face
        face = primary.last
        check(primary.length > 1 && face.is_a?(Sketchup::Face) && face.loops.length == 1 &&
              primary[-2].definition.manifold? && @a['expected_mm'], 'RAW_CONNECTED')
        check(face.edges.all? { |edge| edge.faces.length == 2 }, 'RAW_CONNECTED')
      else
        container_target(primary)
      end
      @targets = [primary]
      controls = @params.fetch('protect', []).map { |key| resolve(key) }
      @all = @params['scope'] == 'all_instances'
      if @all
        check(!@face && @action != 'copy_entity', 'UNSUPPORTED')
        walk_groups do |branch|
          @targets << branch if branch != primary && branch.last.definition == primary.last.definition
        end
        check(@targets.size <= 12, 'LIMIT')
        @targets.each do |list|
          check(!restricted(list) && list[0...-1].all? { |e| e.definition.instances.length == 1 }, 'SHARED')
        end
      else
        top = primary.find_index { |e| container?(e) && e.definition.instances.length > 1 }
        if top
          walk_groups do |branch|
            next unless branch.last.definition == primary[top].definition && branch != primary.take(top + 1)
            controls << (branch + primary.drop(top + 1))
            check(controls.size <= 24, 'LIMIT')
          end
        end
      end
      @controls = controls.uniq
      check((@controls & @targets).empty?, 'INVALID_ARGUMENT')
      @before = @targets.map { |list| describe_path(list) }
      @protected = @controls.map { |list| describe_path(list) }
      if @params['anchor'] == 'center'
        check(@action == 'resize_entity' && !@a['pivot'], 'INVALID_ARGUMENT')
        @a['pivot'] = xyz(primary.last.definition.bounds.center)
      end
      @predicted = @targets.map { |list| predict(list) }
      @preview = region(@before + @protected, @predicted)
      { operation: @a, units: 'mm', space: @action == 'resize_entity' ? 'local' : @a.fetch('space', 'world'),
        scope: @params['scope'], targets: @before, expected: @predicted,
        descendants: primary.last.respond_to?(:definition) ? primary.last.definition.entities.length : 0,
        protected: @protected, preview_region_mm: @preview,
        isolate: primary[0...-1].select { |e| e.definition.instances.length > 1 }.map { |e| pid(e) },
        checks: %w[occurrence_identity transform dimensions protected_neighbors] }
    end

    def predict(list)
      return { requested: @a } unless TRANSFORM.include?(@action)
      operation = @a
      change = delta(list)
      @a = operation
      expected = change * world(list)
      bb = list.last.definition.bounds
      points = 8.times.map { |i| xyz(expected * bb.corner(i)) }
      { origin_mm: xyz(expected.origin), center_mm: xyz(expected * bb.center),
        matrix: expected.to_a, corners: points, dimensions_mm: @a['dimensions'] }
    end

    def region(rows, predictions)
      pts = rows.flat_map { |e| e[:world].values_at(:min, :max) }.compact
      pts += predictions.flat_map { |e| e.fetch(:corners, []) }
      low, high = pts.transpose.map(&:minmax).transpose
      check(low && high && low != high, 'INVALID_GEOMETRY')
      [low, high]
    end

    def isolate(list)
      list = list.dup
      # Rebuild each suffix by type, local transform, labels and geometry. A
      # coincident duplicate makes this mapping ambiguous and aborts the edit.
      list[0...-1].each_with_index do |_old, i|
        next unless list[i].definition.instances.length > 1
        expected = signature(list)
        list[i].make_unique
        check(list[i].definition.instances.length == 1, 'SHARED')
        (i + 1...list.length).each do |j|
          candidates = list[j - 1].definition.entities.select do |e|
            visit
            e.typename == expected[j].first && signature([e]).first == expected[j]
          end
          check(candidates.length == 1, 'AMBIGUOUS_TARGET')
          list[j] = candidates.first
        end
        check(resolve(path(list)) == list, 'STALE_PLAN')
      end
      list
    end

    def verify_result(list, row, i)
      pred = @predicted[i]
      case @action
      when *TRANSFORM
        check(world(list).to_a.zip(pred[:matrix]).all? { |a, b| (a - b).abs < 1e-6 }, 'BAD_TRANSFORM')
        if @action == 'resize_entity'
          tol = [@a.fetch('tolerance_mm', 0.01), 0.1].min
          check(verify(@a['dimensions'], row[:local_mm], tol)[:within_tolerance], 'DIMENSION_MISMATCH')
          if @params['anchor'] == 'center'
            check(norm(sub(row[:world][:center], @before[i][:world][:center])) < 0.001, 'DIMENSION_MISMATCH')
          end
        end
        if @action != 'copy_entity' && @before[i][:shared_ancestors].empty?
          check(row[:definition_id] == @before[i][:definition_id], 'SHARED')
        end
      when 'apply_material' then check(list.last.material&.name == @a['material'], 'INVALID_GEOMETRY')
      when 'rename_entity' then check(list.last.name == @a['name'], 'INVALID_GEOMETRY')
      when 'assign_tag' then check(list.last.layer.name == @a['tag'], 'INVALID_GEOMETRY')
      when 'update_entity_attributes'
        check(@a['attributes'].all? { |k, v| row[:attributes][k] == v }, 'INVALID_GEOMETRY')
      end
    end

    def execute
      after = @targets.map.with_index do |list, i|
        list = isolate(list) unless @all
        engine = Engine.new(@m, @a.merge('target' => path(list)))
        engine.prepare(@command)
        result = engine.run
        found = resolve(result.fetch(:instance_path, path(list)))
        row = describe_path(found)
        verify_result(found, row, i)
        row
      end
      controls = @protected.map do |prior|
        row = describe_path(resolve(prior[:instance_path]))
        check(row[:definition_id] == prior[:definition_id] && row[:fingerprint] == prior[:fingerprint] &&
              row[:attributes] == prior[:attributes] && row[:local_mm].zip(prior[:local_mm]).all? { |a, b| (a - b).abs < 0.001 },
              'NEIGHBOR_CHANGED')
        row
      end
      { before: @before, after: after, protected_after: controls, validation: { passed: true } }
    end
  end
end
