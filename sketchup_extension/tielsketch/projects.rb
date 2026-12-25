# frozen_string_literal: true

module TielSketch
  class Workspace
    def version(n)
      return [@index.fetch('baseline'), 0] if n == 0 && @index['baseline']
      [revision(n).fetch('output'), n]
    end

    def backup_record(key)
      b = @index['backups'].find { |item| item['backup_id'] == key }
      check(b, 'ENTITY_NOT_FOUND')
      verify(b)
      [b, b['parent']]
    end

    def immutable_entry
      rows = [@index['baseline'], @index['snapshot']].compact.map { |e| [e, e.fetch('parent', 0)] }
      rows += @index['backups'].map { |e| [e, e['parent']] }
      rows.each { |e, n| return [e, n] if file(e['file']).casecmp?(@source) }
      n = @index['revisions'].find { |i| file(revision_path(i)).casecmp?(@source) }
      check(n, 'PROJECT_CONFLICT')
      version(n)
    end

    def clean!
      check(!@model.modified? && !@model.path.empty?, 'UNSAVED')
      check(!@model.active_path && !@changes.transaction, 'EDIT_CONTEXT')
      check(!@index['pending'], 'RECOVERY_REQUIRED')
    end

    def open_verified(record)
      clean!
      p = verify(record)
      unless @source.casecmp?(p)
        Sketchup.open_file(p)
        active = Sketchup.active_model
        check(active && !active.path.empty? && !active.modified? && @files.local(active.path).casecmp?(p), 'OPEN_FAILED')
        verify(record)
        (@index['reopened'] ||= []) << record['sha256']
        @index['reopened'].uniq!
        persist
      end
      { active_path: p, project_id: id, sha256: record['sha256'], native_reopen: 'verified' }
    end

    def sync!
      authorize!
      check(!@changes.transaction && !@index['pending'] && @index['dirty_token'] == @token, 'RECOVERY_REQUIRED')
      doc = revision(@index['head'])
      check(doc['committed_revision'] == @changes.revision, 'STALE_REVISION')
      path = verify(@index['working'])
      check(@source.casecmp?(path) && @model.save && @files.local(@model.path).casecmp?(path), 'BACKUP_FAILED')
      @index['working'].merge!('sha256' => @files.hash_file(path), 'bytes' => File.size(path), 'utc' => now)
      @index.delete('dirty_token')
      persist
      status
    end

    def report(n)
      return { number: 0, output: version(0).first } if n.zero?
      doc = revision(n)
      { number: n, parent: doc['parent'], action: doc['action'], utc: doc['utc'], output: doc['output'],
        before: doc['before'], result: doc['result'], reopened: doc['reopened'],
        before_image: doc['before_image'], after_image: doc['after_image'] }
    end

    def history(p)
      offset, limit = p.values_at('offset', 'limit')
      versions = @index['revisions'].reverse.drop(offset).take(limit).map do |n|
        revision(n).slice('number', 'parent', 'operation_id', 'utc', 'action', 'output', 'reopened')
      end
      { revisions: versions, backups: @index['backups'].reverse.drop(offset).take(limit),
        revision_count: @index['revisions'].length, backup_count: @index['backups'].length }
    end

    def manage(p, granted)
      action = p['action']
      return status if action == 'status'
      if action == 'enroll' && !@index
        check(@model.tools.active_tool_name == 'SelectionTool', 'EDIT_CONTEXT')
        return enroll(snapshot: p['snapshot'])
      end
      check(@index, 'WORKING_REQUIRED')
      return history(p) if action == 'list'
      return summary if action == 'storage'
      if action == 'compare'
        return { basis: 'Recorded changes and native measurements. Cross-version matches unconfirmed.',
                 first: report(p['number']), second: report(p['other']) }
      end
      check(!@model.active_path && @model.tools.active_tool_name == 'SelectionTool', 'EDIT_CONTEXT')
      return admin(p, true) if granted
      @files.lock(file('Metadata/session.lock')) { admin(p, false) }
    end

    def admin(p, granted)
      action = p['action']
      if action == 'enroll'
        if working? && @model.modified? && p['snapshot']
          locked do
            @index['snapshot'] = snapshot_state.merge('parent' => @index['head'])
            persist
          end
          return status
        end
        return enroll(snapshot: p['snapshot'])
      end
      if action == 'recover'
        check(granted, 'READ_ONLY')
        out = recover(p['operation_id'])
        Journal.new(p['operation_id']).record('committed', @token) if out[:state] == 'REVISION_VERIFIED'
        return out
      end
      locked do
        case action
        when 'open_working'
          check(!@index['dirty_token'] || (working? && @index['dirty_token'] == @token), 'RECOVERY_REQUIRED')
          open_verified(@index.fetch('working'))
        when 'open_revision' then open_verified(version(p['number']).first)
        when 'open_backup' then open_verified(backup_record(p['backup_id']).first)
        when 'restore'
          clean!
          entry, parent = p['backup_id'] ? backup_record(p['backup_id']) : version(p['number'])
          new_work(entry, parent)
          status
        else
          check(granted, 'READ_ONLY')
          authorize!
          check(!@index['pending'], 'RECOVERY_REQUIRED')
          case action
          when 'backup' then backup!(SecureRandom.hex(16), 'manual')
          when 'checkpoint' then checkpoint!
          when 'sync_working' then sync!
          when 'configure'
            @index['interval_minutes'] = p['interval_minutes']
            persist
            status
          else raise Fault, 'INVALID_ARGUMENT'
          end
        end
      end
    end
  end

  class Dispatcher
    PROJECT = %w[manage_project plan_edit apply_edit find_occurrences plan_architecture inspect_architecture].freeze
    FIELDS = {
      'plan_architecture' => %w[mode elements],
      'manage_project' => %w[action number other backup_id operation_id snapshot interval_minutes offset limit],
      'plan_edit' => %w[operation fingerprint protect anchor scope],
      'apply_edit' => %w[plan_id operation_id]
    }.freeze

    def validate_project(name, p)
      invalid unless SAFE_ID.match?(p['model_id'].to_s) && integer(p['revision'], 0, 2**63 - 1)
      if name == 'inspect_architecture'
        invalid unless (p.keys - %w[model_id revision tolerance_mm]).empty? &&
                       p['tolerance_mm'].is_a?(Numeric) && p['tolerance_mm'].between?(0.001, 0.1)
        return
      end
      return if name == 'find_occurrences'
      invalid unless (p.keys - %w[model_id revision session_id] - FIELDS.fetch(name)).empty?
      invalid unless SAFE_ID.match?(p['session_id'].to_s)
      case name
      when 'manage_project'
        invalid unless integer(p['offset'], 0, 100_000) && integer(p['limit'], 1, 25)
        invalid unless [false, true].include?(p['snapshot'])
        invalid if p['action'] == 'configure' && !integer(p['interval_minutes'], 0, 1440)
        invalid if p['action'] == 'restore' && !!p['number'] == !!p['backup_id']
      when 'plan_edit'
        invalid unless p['operation'].is_a?(Hash) && %w[occurrence all_instances].include?(p['scope']) &&
                       %w[origin center].include?(p['anchor']) && p['protect'].is_a?(Array) &&
                       p['protect'].size <= 12 && p['protect'].all? { |s| PATH.match?(s.to_s) }
      when 'apply_edit'
        invalid unless %w[operation_id plan_id].all? { |k| SAFE_ID.match?(p[k].to_s) }
      end
    end

    def project_request(name, p, state, session)
      return Architecture.new(@model, p).inspect_model if name == 'inspect_architecture'
      return Occurrences.new(@model, p, nil).search if name == 'find_occurrences'
      raise Fault, 'STALE_SESSION' unless session == p['session_id']
      permission = mode(session)
      workspace = @grant&.workspace
      ws = workspace || Workspace.new(@model, @token, @changes)
      ws.reload if workspace
      if name == 'manage_project'
        raise Fault, 'BUSY' if @changes.transaction && !%w[status list compare storage].include?(p['action'])
        original_path = @model.path
        begin
          out = ws.manage(p, !!workspace)
        ensure
          current = Sketchup.active_model
          detach if current && current.path != original_path
        end
        if p['action'] == 'restore'
          revoke(session)
        end
        identity
        return out.merge(permission: mode(session), viewport_enabled: visual?(session),
                         active_tool: @model.tools.active_tool_name, title: @model.title, units: ModelInspector.new(@model, {}) {}.units, process_id: Process.pid)
      end
      selected = @model.selection.map(&:persistent_id).sort
      if %w[plan_edit plan_architecture].include?(name)
        plan = name == 'plan_edit' ? ChangePlan.new(@model, p, nil).prepare_plan : Architecture.new(@model, p).prepare_plan
        key = SecureRandom.hex(16)
        @plans.shift if @plans.size >= 12
        @plans[key] = [state, selected, p, plan, TielSketch.now + 600]
        return plan.merge(plan_id: key, next_revision: ws.index && ws.next_number,
                          backup_folder: ws.index && ws.file('Backups'), working: !!ws.working?)
      end
      raise Fault, 'READ_ONLY' unless permission == 'EDIT_ENABLED' && workspace
      old, selection, params, expected, expiry = @plans.delete(p['plan_id'])
      raise Fault, 'STALE_PLAN' unless old == state && selection == selected && params['session_id'] == session &&
                                       expiry > TielSketch.now && !@changes.transaction
      if params.key?('elements')
        plan = Architecture.new(@model, params)
        operation = params.slice('elements', 'mode').merge('action' => 'architecture')
      else
        plan = ChangePlan.new(@model, params, nil)
        operation = params['operation']
      end
      raise Fault, 'STALE_PLAN' unless plan.prepare_plan == expected
      step = operation.merge('operation_id' => p['operation_id'])
      if expected[:noop]
        workspace.authorize!
        raise Fault, 'RECOVERY_REQUIRED' if workspace.index['pending']
        Journal.new(p['operation_id']).record('unchanged', @token)
        return { state: 'UNCHANGED', undo_available: false, changed: [] }
      end
      @grant.execute(name, step, state[:revision], plan: plan, visual: @visual) do
        identity == state && mode(session) == 'EDIT_ENABLED'
      end
    end
  end
end
