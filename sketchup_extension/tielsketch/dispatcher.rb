# frozen_string_literal: true

module TielSketch
  class Changes < Sketchup::ModelObserver
    # Keep checkpoint identity across permission changes for this document only.
    attr_accessor :checkpoint_serial
    attr_reader :revision, :dirty_at, :serial, :transaction

    def initialize
      @revision = @serial = 0
    end

    def changed(*)
      @revision += 1
    end

    def onTransactionStart(*)
      @transaction = true
    end

    def onTransactionEmpty(*)
      @transaction = false
    end

    def onTransactionAbort(*)
      @transaction = false
      changed
    end

    def onTransactionCommit(*)
      @transaction = false
      @serial += 1
      @dirty_at = TielSketch.now
      changed
    end
    alias onTransactionUndo onTransactionCommit
    alias onTransactionRedo onTransactionCommit
    def onSaveModel(*)
      changed unless @copy_in_progress
    end

    def saving_copy
      @copy_in_progress = true
      yield
    ensure
      @copy_in_progress = false
    end
    alias onActivePathChanged changed
  end

  class SelectionChanges < Sketchup::SelectionObserver
    def initialize(observer)
      @observer = observer
    end

    def changed(*)
      @observer.changed
    end

    alias onSelectionAdded changed
    alias onSelectionRemoved changed
    alias onSelectionBulkChange changed
    alias onSelectionCleared changed
  end

  class Dispatcher
    AUDIT_ONLY = ENV['TIELSKETCH_AUDIT_ONLY'] == '1'
    SYSTEM = %w[ping get_sketchup_version get_diagnostics].freeze
    PAGES = %w[get_selected_entities get_groups get_components get_materials get_tags get_scenes get_model_hierarchy].freeze
    COMMANDS = (PROJECT + Visual::COMMANDS + Contract::READS + Contract::WRITES + SYSTEM + PAGES + %w[audit_model get_active_model get_model_info get_model_units get_model_statistics
                                   get_entity_info get_camera_info get_model_bounds]).freeze
    SAFE_ID = /\A[0-9a-f]{32}\z/
    PATH = /\A[1-9][0-9]{0,18}(\.[1-9][0-9]{0,18}){0,31}\z/

    def initialize(diagnostics)
      @plans = {}
      @diag = diagnostics
    end

    def idle(session)
      return unless @grant&.workspace && TielSketch.now >= (@next_idle || 0)
      @next_idle = TielSketch.now + 5
      return unless mode(session) == 'EDIT_ENABLED'
      @grant.workspace.idle!
    rescue StandardError
      @next_idle = TielSketch.now + 60
      @diag.failure('CHECKPOINT_DEFERRED')
    end

    def visual?(session)
      identity
      @visual = nil unless @visual&.valid?(session, @model)
      !!@visual
    end

    def toggle_visual(session)
      @visual = visual?(session) ? nil : VisualGrant.new(session, @model)
    end

    def revoke(session)
      @audit = nil if @audit&.session == session
      @plans.delete_if { |_, entry| entry[2]['session_id'] == session }
      @visual = nil if @visual&.session == session
      return unless @grant&.session == session
      grant, @grant = @grant, nil
      grant.close
      Sketchup.status_text = 'TielSketch MCP | DISCONNECTED' if Sketchup.respond_to?(:status_text=)
    end

    def mode(session)
      identity
      if @grant && !@grant.valid?(@model, @token, session)
        @grant.close
        @grant = nil
        Sketchup.status_text = 'TielSketch MCP | READ_ONLY' if Sketchup.respond_to?(:status_text=)
      end
      @grant ? 'EDIT_ENABLED' : 'READ_ONLY'
    end

    def toggle(session, disposable = false)
      raise Fault, 'READ_ONLY' if AUDIT_ONLY
      if mode(session) == 'READ_ONLY'
        grant = Operations.new(@model, @token, session, @changes)
        if disposable
          grant.disposable!
        else
          grant.bind_workspace(Workspace.new(@model, @token, @changes).authorize!)
        end
        @grant = grant
      else
        @plans.delete_if { |_, entry| entry[2]['session_id'] == session }
        @grant.close
        @grant = nil
      end
    end

    def permissions(session)
      identity.merge(mode: mode(session), camera: visual?(session),
                     target: @grant ? (@grant.workspace ? 'Managed working copy' : 'Disposable test') : 'Inspection',
                     deletion: @grant ? @grant.delete_seconds(@changes.revision) : 0)
    end

    def arm(session)
      mode(session) == 'EDIT_ENABLED' && @grant.arm(@changes.revision)
    end

    def detach
      @audit = nil
      @plans.clear
      @visual = nil
      revoke(@grant.session) if @grant
      @model.remove_observer(@changes) if @model && @changes
      @model.selection.remove_observer(@selection) if @model && @selection
    rescue StandardError
      # A just-closed model may already have invalidated its observer handles.
      nil
    ensure
      @model = @token = @changes = @selection = nil
    end

    def identity
      current = Sketchup.active_model
      unless @model.equal?(current)
        detach
        if current
          @model = current
          @changes = Changes.new
          @selection = SelectionChanges.new(@changes)
          @model.add_observer(@changes)
          @model.selection.add_observer(@selection)
          @token = SecureRandom.hex(16)
        end
      end
      { model: @token, revision: @changes&.revision }
    end

    def validate(command, p)
      raise Fault, 'UNSUPPORTED' unless COMMANDS.include?(command)
      return Audit.validate(p) if command == 'audit_model'
      if AUDIT_ONLY && ((command == 'capture_viewport' && p['preserve_camera'] != true) || Contract::WRITES.include?(command) || %w[control_camera manage_project apply_edit plan_edit plan_architecture].include?(command))
        raise Fault, 'READ_ONLY'
      end
      return validate_project(command, p) if PROJECT.include?(command)
      if Visual::COMMANDS.include?(command)
        invalid unless p['model_id'].is_a?(String) && SAFE_ID.match?(p['model_id']) && integer(p['revision'], 0, 2**63 - 1)
        return
      end
      if Contract::WRITES.include?(command) || Contract::READS.include?(command)
        invalid unless p['model_id'].is_a?(String) && SAFE_ID.match?(p['model_id']) && integer(p['revision'], 0, 2**63 - 1)
        invalid if p.key?('detail') && ![true, false].include?(p['detail'])
        if Contract::WRITES.include?(command)
          invalid unless %w[session_id operation_id].all? { |k| p[k].is_a?(String) && SAFE_ID.match?(p[k]) }
          keys = Contract::BIND
          if command == Contract::BATCH
            invalid unless (p.keys - keys - %w[detail atomic operations]).empty?
          elsif command == 'save_test_model'
            invalid unless (p.keys - keys).empty?
          end
        elsif command == 'get_operation_status'
          invalid unless p.keys.sort == %w[model_id operation_id revision]
        else
          invalid if p.key?('operation_id') || p.key?('session_id')
        end
        return
      end
      keys = []
      keys += %w[model_id revision] unless SYSTEM.include?(command) || command == 'get_active_model'
      if PAGES.include?(command)
        keys += %w[offset limit]
        invalid unless integer(p['offset'], 0, 100_000) && integer(p['limit'], 1, 100)
        invalid if p['offset'].positive? && !(p['model_id'] && p['revision'])
      end
      if command == 'get_model_hierarchy'
        keys << 'depth'
        invalid unless integer(p['depth'], 1, 8)
      elsif command == 'get_entity_info'
        keys += %w[persistent_id instance_path]
        key = p['instance_path']
        invalid unless p['model_id'] && key.is_a?(String) && PATH.match?(key) &&
                       key.split('.').last == p['persistent_id']
      end
      invalid unless (p.keys - keys).empty?
      invalid if p.key?('model_id') && !(p['model_id'].is_a?(String) && SAFE_ID.match?(p['model_id']))
      invalid if p.key?('revision') && !integer(p['revision'], 0, 2**63 - 1)
    end

    def integer(value, min, max)
      value.is_a?(Integer) && value.between?(min, max)
    end

    def invalid
      raise Fault, 'INVALID_ARGUMENT'
    end

    def read(req)
      name, params = req.values_at('command', 'params')
      invalid unless params.is_a?(Hash)
      validate(name, params)
      state = identity
      case name
      when 'ping'
        return { extension_version: VERSION, permission: mode(req["session"]), viewport_enabled: visual?(req["session"]) }
      when 'get_diagnostics'
        return { extension_version: VERSION, permission: mode(req["session"]), viewport_enabled: visual?(req["session"]), ruby: RUBY_VERSION, sketchup: Sketchup.version,
                 extension: @diag.summary }
      when 'get_sketchup_version'
        return { sketchup_version: Sketchup.version, build: Sketchup.version.split('.').last,
                 ruby_version: RUBY_VERSION, ruby_patchlevel: RUBY_PATCHLEVEL, platform: RUBY_PLATFORM }
      end
      raise Fault, 'MODEL_UNAVAILABLE' unless @model
      unless name == 'get_active_model'
        if req['model'] != @token || params.fetch('model_id', @token) != @token
          raise Fault, 'STALE_MODEL'
        end
        if req['revision'] != state[:revision] || params.fetch('revision', state[:revision]) != state[:revision]
          raise Fault, 'STALE_REVISION'
        end
      end
      if name == 'audit_model'
        raise Fault, 'STALE_SESSION' unless req['session'] == params['session_id']
        raise Fault, 'BUSY' if @changes.transaction || mode(req['session']) != 'READ_ONLY'
        if params['action'] == 'start'
          @audit = Audit.new(@model, params)
          @audit_state = state
        else
          raise Fault, 'STALE_REVISION' unless @audit && @audit_state == state &&
            @audit.session == req['session'] && @audit.cursor == params['cursor']
          if params['action'] == 'cancel'
            @audit = nil
            return { cancelled: true, complete: false }
          end
        end
        scan = @audit
        @audit = nil
        result = scan.page(params['limit']) do
          Fiber.yield
          raise Fault, 'STALE_REVISION' unless identity == state && !@changes.transaction && !@grant
        end
        raise Fault, 'STALE_REVISION' unless identity == state
        @audit = scan if scan.cursor
        return result
      end
      return project_request(name, params, state, req['session']) if PROJECT.include?(name)
      if Visual::COMMANDS.include?(name)
        if %w[capture_viewport control_camera].include?(name)
          raise Fault, 'STALE_SESSION' unless req['session'] == params['session_id']
          raise Fault, 'VIEW_DENIED' unless visual?(req['session'])
        end
        result = Visual.new(@model, params, @visual).execute_visual(name)
        raise Fault, 'STALE_REVISION' unless identity == state
        return result
      end
      if Contract::WRITES.include?(name)
        raise Fault, 'STALE_SESSION' unless req['session'] == params['session_id']
        raise Fault, 'READ_ONLY' unless mode(req['session']) == 'EDIT_ENABLED'
        raise Fault, 'BUSY' if @changes.transaction
        outcome = @grant.execute(name, params, state[:revision], visual: @visual) do
          identity == state && mode(req['session']) == 'EDIT_ENABLED'
        end
        mode(req['session'])
        return outcome
      end
      return Journal.new(params['operation_id']).status if name == 'get_operation_status'
      if Contract::READS.include?(name)
        engine = Engine.new(@model, params)
        engine.prepare(name)
        return engine.run
      end
      start = TielSketch.now
      inspector = ModelInspector.new(@model, params) do
        if TielSketch.now - start >= 0.004
          Fiber.yield
          raise Fault, 'STALE_REVISION' unless identity == state
          start = TielSketch.now
        end
      end
      result = inspector.read(name)
      raise Fault, 'STALE_REVISION' unless identity == state
      result
    end
  end
end
