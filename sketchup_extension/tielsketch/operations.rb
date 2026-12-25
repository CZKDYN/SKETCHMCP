# frozen_string_literal: true

module TielSketch
  # One file per user intent survives disconnections and application restarts.
  class Journal
    def initialize(id)
      raise Fault, 'INVALID_ARGUMENT' unless id.is_a?(String) && Dispatcher::SAFE_ID.match?(id)
      Storage.check!
      @path = File.join(Storage.runtime, "#{id}.intent")
    end

    def record(status, model)
      File.open(@path, %w[pending unchanged].include?(status) ? 'wbx' : 'ab') do |io|
        io.puts(JSON.generate(status: status, model: model, utc: Time.now.utc.iso8601))
        io.flush
        io.fsync
      end
    rescue Errno::EEXIST
      raise Fault, 'DUPLICATE'
    rescue SystemCallError, IOError
      raise Fault, 'UNKNOWN_OUTCOME'
    end

    def status
      JSON.parse(File.readlines(@path).last)
    rescue Errno::ENOENT
      { status: 'not_found' }
    rescue StandardError
      raise Fault, 'UNKNOWN_OUTCOME'
    end
  end

  class Operations
    attr_reader :session, :backup, :token, :workspace

    def initialize(model, token, session, observer = nil)
      @observer = observer
      @m, @token, @session = model, token, session
      @source = model.path
      @eligible = @source.empty? && model.title.empty? && !model.modified? &&
              model.entities.length <= 1 && !model.active_path
    end

    def bind_workspace(workspace)
      @writer = File.open(workspace.file('Metadata/session.lock'), 'a+b')
      unless @writer.flock(File::LOCK_EX | File::LOCK_NB)
        @writer.close
        raise Fault, 'BUSY'
      end
      @workspace = workspace
    end

    def close
      @writer&.close
    end

    def managed(command, p, plan, visual, &current)
      key = p.fetch('operation_id')
      source = p['operations'] || [p]
      request = source.map { |a| a.reject { |k, _| Contract::BIND.include?(k) } }
      label = p.fetch('action', command)
      engine = Engine.new(@m, p) unless plan
      engine&.prepare(command)
      j = Journal.new(key)
      j.record('pending', @token)
      begin
        result = @workspace.edit(key, label, plan, visual, request, current) do
          transaction(label) { plan ? plan.execute : engine.run }
        end
      rescue StandardError => e
        j.record(e.is_a?(Fault) && e.message != 'UNKNOWN_OUTCOME' ? 'refused_or_aborted' : 'unknown', @token)
        raise
      end
      j.record(result[:state] == 'REVISION_VERIFIED' ? 'committed' : 'recovery_required', @token)
      result.merge(undo_available: true)
    end

    def disposable!
      raise Fault, 'TEST_ONLY' unless @eligible
      save_new(initial: true)
      @source = @m.path
      raise Fault, 'BACKUP_FAILED' if @source.empty?
      @test = true
    end

    def valid?(model, token, session)
      !@sealed && model.equal?(@m) && token == @token && session == @session && @source == model.path
    end

    def delete_seconds(revision)
      item, rev, expiry = @armed
      return 0 unless item && item.valid? && rev == revision && !@m.active_path &&
                      @m.selection.length == 1 && @m.selection.include?(item)
      [(expiry - TielSketch.now).ceil, 0].max
    end

    def arm(revision)
      item = @m.selection.first
      return false unless @m.selection.length == 1 && !@m.active_path &&
                          (item.is_a?(Sketchup::Group) || item.is_a?(Sketchup::ComponentInstance))
      @armed = [item, revision, TielSketch.now + 45]
      true
    end

    def save_new(final: false, initial: false)
      Storage.check!
      raise Fault, 'TEST_ONLY' if final && !(@test && @source == @m.path)
      label = initial ? 'Seed' : (final ? 'Test' : 'Backup')
      name = "#{label}-#{Time.now.utc.strftime('%Y%m%d-%H%M%S-%L')}-#{SecureRandom.hex(8)}.skp"
      path = File.expand_path(File.join(Storage.runtime, name)).encode('UTF-8')
      raise Fault, 'BACKUP_FAILED' if File.exist?(path) || File.symlink?(path)
      ok = if final || initial
             @m.save(path, Sketchup::Model::VERSION_2021)
           else
             @m.save_copy(path, Sketchup::Model::VERSION_2021)
           end
      unless ok && File.file?(path) && File.size(path) > 64
        Diagnostics.new.failure("SAVE_VERIFY returned=#{!!ok} exists=#{File.file?(path)}")
        raise Fault, 'BACKUP_FAILED'
      end
      @sealed = true if final
      { file: name, bytes: File.size(path) }
    rescue Fault
      raise
    rescue StandardError => e
      location = e.backtrace_locations.first
      Diagnostics.new.failure("SAVE_EXCEPTION #{e.class} #{File.basename(location.path)} #{location.lineno}")
      raise Fault, 'BACKUP_FAILED'
    end

    def transaction(label)
      raise Fault, 'BUSY' if @open
      raise Fault, 'TRANSACTION_FAILED' unless @m.start_operation("TielSketch #{label}", true)
      @open = true
      begin
        result = yield
        raise Fault, 'TOO_LARGE' if JSON.generate(result).bytesize > 650_000
        raise Fault, 'STALE_MODEL' unless @m.equal?(Sketchup.active_model)
        raise Fault, 'TRANSACTION_FAILED' unless @m.commit_operation
        @open = false
        result
      ensure
        if @open
          @open = false
          unless (@m.abort_operation rescue false)
            @sealed = true
            raise Fault, 'UNKNOWN_OUTCOME'
          end
        end
      end
    end

    def execute(command, p, revision, plan: nil, visual: nil, &current)
      raise Fault, 'EDIT_CONTEXT' if @m.active_path || @m.active_layer != @m.layers[0]
      raise Fault, 'BUSY' if @workspace && @m.tools.active_tool_name != 'SelectionTool'
      @workspace&.authorize!
      raise Fault, 'RECOVERY_REQUIRED' if @workspace&.index&.fetch('pending', nil)
      id = p.fetch('operation_id')
      journal = Journal.new(id)
      start = TielSketch.now
      final = command == 'save_test_model'
      selection = command == 'manage_entities' && %w[select_entities clear_selection].include?(p['action'])
      if command == 'delete_entity'
        item, rev, expiry = @armed
        @armed = nil
        unless item && item.valid? && rev == revision && expiry > start &&
               @m.selection.length == 1 && @m.selection.include?(item) && p['target'] == item.persistent_id.to_s
          raise Fault, 'DELETE_DENIED'
        end
      end
      if @workspace
        raise Fault, 'TEST_ONLY' if final
        return managed(command, p, plan, visual, &current) unless selection
      end
      engine = Engine.new(@m, p)
      engine.prepare(command) unless final
      journal.record('pending', @token)
      begin
        @backup ||= @observer ? @observer.saving_copy { save_new } : save_new unless selection && @workspace
        raise Fault, 'STALE_REVISION' unless current.call
        label = p.fetch('action', command)
        result = if final
                   { output: save_new(final: true) }
                 elsif selection
                   engine.run
                 else
                   transaction(label) { engine.run }
                 end
      rescue StandardError => e
        journal.record(e.is_a?(Fault) && e.message != 'UNKNOWN_OUTCOME' ? 'refused_or_aborted' : 'unknown', @token)
        raise
      end
      journal.record('committed', @token)
      { operation_id: id, operation: label, backup: @backup, undo_available: !final && !selection,
        elapsed_ms: ((TielSketch.now - start) * 1000).round(3), warnings: [], created_entities: [],
        modified_entities: [], measurements: {}, validation: { passed: true } }.merge(result)
    end
  end
end
