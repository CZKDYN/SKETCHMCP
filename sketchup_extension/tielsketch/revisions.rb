# frozen_string_literal: true

module TielSketch
  class Workspace
    def operation_path(key)
      check(key.is_a?(String) && key.match?(/\A[a-f0-9]{32}\z/), 'INVALID_ARGUMENT')
      file("Metadata/operations/#{key}.json")
    end

    def record(op, phase)
      op['phase'] = phase
      op['steps'][phase] = now
      @files.write(operation_path(op['operation_id']), op, replace: phase != 'intent')
    end

    def revision(n)
      check(n.is_a?(Integer) && @index['revisions'].include?(n), 'ENTITY_NOT_FOUND')
      path = file(manifest_path(n))
      check(@index.dig('hashes', n.to_s) == @files.hash_file(path), 'PROJECT_CONFLICT')
      doc = @files.read(path)
      check(doc['project_id'] == id && doc['number'] == n && doc.dig('output', 'file') == revision_path(n) &&
            (doc['parent'] == 0 || (@index['revisions'].include?(doc['parent']) && doc['parent'] < n)), 'PROJECT_CONFLICT')
      verify(doc.fetch('output'))
      doc.merge('reopened' => @index.fetch('reopened', []).include?(doc['output']['sha256']))
    end

    def backup!(key, kind = 'preedit')
      data = publish("Backups/#{label}__#{kind}_#{tag}_#{key}.skp")
      data.merge!('backup_id' => key, 'parent' => @index['head'], 'kind' => kind)
      @index['backups'] << data
      persist
      data
    end

    def image(op, phase, grant, region)
      return { 'warning' => 'VIEW_DENIED' } unless grant && grant.valid?(grant.session, @model)
      detail = region && (region[1][2] - region[0][2]).abs < 600
      token = SecureRandom.hex(16)
      p = { 'view' => 'front', 'projection' => 'parallel', 'margin_percent' => 9,
            'target' => 'region', 'paths' => [], 'points_mm' => [], 'region_mm' => region,
            'capture_id' => token, 'width' => detail ? 1920 : 960, 'height' => detail ? 1080 : 540,
            'format' => 'PNG', 'quality' => 92, 'transparent' => false, 'antialias' => true,
            'preserve_camera' => true, 'require_framed' => false, 'session_id' => grant.session }
      unless region
        p.delete('region_mm')
        p.merge!('target' => 'model', 'view' => 'current')
      end
      data = Visual.new(@model, p, grant).execute_visual('capture_viewport')
      raw = File.join(Storage.runtime, "view-#{token}.png")
      rel = format('Screenshots/%s/%s_v%03d_%s_%s.png', phase, label, op['number'], phase.downcase, token[0, 8])
      dest = file(rel)
      check(data[:restored] && @files.hash_file(raw) == data[:sha256], 'RESTORE_FAILED')
      File.open(dest, 'wbx') { |io| IO.copy_stream(raw, io) }
      check(@files.hash_file(dest) == data[:sha256], 'BAD_IMAGE')
      { 'file' => rel, 'sha256' => data[:sha256], 'camera' => data[:camera], 'utc' => data[:captured_utc],
        'export_ms' => data[:export_ms], 'width' => p['width'], 'height' => p['height'] }
    rescue StandardError => e
      { 'warning' => e.is_a?(Fault) ? e.message : 'IMAGE_IO' }
    ensure
      cleanup_preview(raw, data[:sha256]) if raw
    end

    # Only remove this export's exact bytes. Cleanup must not mask a save result.
    def cleanup_preview(path, digest)
      File.delete(path) if @files.hash_file(path) == digest
    rescue Fault, SystemCallError, IOError
      nil
    end

    def intent(key, action, before, request)
      check(!@index['pending'], 'RECOVERY_REQUIRED')
      check(!@index['dirty_token'] || @index['dirty_token'] == @token, 'RECOVERY_REQUIRED')
      revision(@index['head']) unless @index['head'].zero?
      op = { 'operation_id' => key, 'project_id' => id, 'number' => next_number, 'parent' => @index['head'],
             'source_sha256' => @index.dig('baseline', 'sha256'), 'version' => VERSION, 'action' => action,
             'working' => @index.dig('working', 'file'), 'token' => @token, 'steps' => {},
             'requested' => request, 'before' => before, 'utc' => now }
      record(op, 'intent')
      @index['pending'] = key
      persist
      op
    end

    def cancel_intent(op)
      record(op, 'aborted')
      @index.delete('pending')
      persist
    end

    def evidence(paths)
      rows = paths.compact.uniq.select { |s| Dispatcher::PATH.match?(s) }.take(12)
      return [] if rows.empty?
      inspector = Occurrences.new(@model, {}, nil)
      rows.filter_map do |path|
        inspector.describe_path(inspector.resolve(path))
      rescue Fault
        nil
      end
    end

    def edit(key, action, plan, grant, request, current)
      locked do
        authorize!
        before = plan ? plan.before : evidence(request.flat_map { |step| [step['target'], *step['targets']] })
        op = intent(key, action, before, request)
        begin
          t = TielSketch.now
          op['backup'] = backup!(key)
          op['backup_ms'] = ((TielSketch.now - t) * 1000).round(3)
          record(op, 'backup_verified')
          op['before_image'] = image(op, 'Before', grant, plan&.preview)
          check(op['before_image']['warning'] != 'RESTORE_FAILED', 'RESTORE_FAILED')
          check(current.call, 'STALE_REVISION')
          record(op, 'dispatch')
          result = yield
        rescue StandardError => e
          cancel_intent(op) unless e.is_a?(Fault) && e.message == 'UNKNOWN_OUTCOME'
          raise
        end
        begin
          result[:after] ||= evidence([*result[:created_entities], *result[:modified_entities]])
          op['result'] = JSON.parse(JSON.generate(result.slice(:after, :protected_after, :created_entities, :modified_entities, :measurements)))
          op['committed_revision'] = @changes.revision
          record(op, 'committed')
          op['after_image'] = image(op, 'After', grant, plan&.preview)
          if op['after_image']['warning'] == 'RESTORE_FAILED'
            record(op, 'committed')
            raise Fault, 'RESTORE_FAILED'
          end
          check(@model.equal?(Sketchup.active_model) && @changes.revision == op['committed_revision'], 'RECOVERY_REQUIRED')
          record(op, 'checked')
          result.merge(finish(op))
        rescue StandardError => e
          problem = e.is_a?(Fault) ? e.message : e.class.name
          { state: 'RECOVERY_REQUIRED', operation_id: key, backup: op['backup'],
            message: op['phase'] == 'published' ? 'REVISION PUBLISHED — INDEX PENDING' : 'EDIT APPLIED — REVISION NOT SAVED',
            reason: problem, number: op['number'] }
        end
      end
    end

    def finish(op)
      key, n = op.values_at('operation_id', 'number')
      check(@index['pending'] == key && op['parent'] == @index['head'] &&
            op['project_id'] == id && op['working'] == @index.dig('working', 'file'), 'RECOVERY_REQUIRED')
      verify(op.fetch('backup'))
      rel = revision_path(n)
      unless File.file?(file(rel))
        check(op['token'] == @token && op['committed_revision'] == @changes.revision &&
              %w[committed checked staged].include?(op['phase']), 'RECOVERY_REQUIRED')
        t = TielSketch.now
        op['output'] = publish(rel) do |data|
          op['output'] = data
          record(op, 'staged')
        end
        op['save_ms'] = ((TielSketch.now - t) * 1000).round(3)
      end
      check(op.dig('output', 'file') == rel, 'PROJECT_CONFLICT')
      verify(op['output'])
      record(op, 'published') unless op['phase'] == 'published'
      doc = JSON.parse(JSON.generate(op.reject { |k, _| %w[token phase].include?(k) }))
      doc['manila'] = Time.iso8601(doc['utc']).getlocal('+08:00').iso8601
      [manifest_path(n), report_path(n)].each do |name|
        path = file(name)
        if File.file?(path)
          check(@files.read(path) == doc, 'PROJECT_CONFLICT')
        else
          @files.write(path, doc)
        end
      end
      @index['revisions'] << n
      (@index['hashes'] ||= {})[n.to_s] = @files.hash_file(file(manifest_path(n)))
      @index['head'] = n
      @index['dirty_token'] = op['token']
      @index.delete('pending')
      persist
      @changes.checkpoint_serial = @changes.serial if @changes.respond_to?(:serial)
      record(op, 'indexed')
      receipt(doc)
    end

    def receipt(doc)
      { state: 'REVISION_VERIFIED', operation_id: doc['operation_id'], number: doc['number'],
        project_id: id, project: @dir, source: @source_path, working: file(@index.dig('working', 'file')),
        parent: doc['parent'], backup: doc['backup'], output: doc['output'], action: doc['action'],
        backup_ms: doc['backup_ms'], save_ms: doc['save_ms'], before_image: doc['before_image'],
        after_image: doc['after_image'], pending: @index['pending'] }
    end

    def recover(key)
      locked do
        op = @files.read(operation_path(key))
        check(op['operation_id'] == key && op['project_id'] == id, 'PROJECT_CONFLICT')
        if @index['revisions'].include?(op['number'])
          doc = revision(op['number'])
          check(doc['operation_id'] == key, 'PROJECT_CONFLICT')
          return receipt(doc)
        end
        if %w[intent backup_verified aborted].include?(op['phase']) && @index['pending'] == key
          cancel_intent(op)
          return { state: 'ABORTED_BEFORE_COMMIT' }
        end
        check(%w[committed checked staged published].include?(op['phase']), 'RECOVERY_REQUIRED')
        if !op['output'] || !File.file?(file(revision_path(op['number'])))
          authorize!
          verify_after!(op)
        end
        finish(op)
      end
    end

    def verify_after!(op)
      Architecture.new(@model, {}).inspect_model if op['action'] == 'architecture'
      rows = op.dig('result', 'after')
      check(rows && !rows.empty? && op['token'] == @token &&
            op['committed_revision'] == @changes.revision, 'RECOVERY_REQUIRED')
      inspector = Occurrences.new(@model, {}, nil)
      rows.each do |prior|
        row = inspector.describe_path(inspector.resolve(prior['instance_path']))
        check(row[:fingerprint] == prior['fingerprint'] && row[:attributes] == prior['attributes'] &&
              row[:local_mm].zip(prior['local_mm']).all? { |a, b| (a - b).abs < 0.001 }, 'RECOVERY_REQUIRED')
      end
    end
  end
end
