# frozen_string_literal: true

module TielSketch
  # A project is bound by a private, local registry. Portable records never
  # supply an absolute destination or a command to execute.
  class Workspace
    include Geometry
    attr_reader :dir, :index, :binding_data, :model
    INDEX = 'Metadata/project.json'
    FOLDERS = %w[Original Working Backups Revisions Screenshots Screenshots/Before
                 Screenshots/After Screenshots/Comparisons Exports Reports Metadata
                 Metadata/revisions Metadata/operations Logs].freeze

    def initialize(model, token, changes)
      @model, @token, @changes = model, token, changes
      @files = ProjectFiles
      @root = @files.root
      @source = model.path.empty? ? nil : @files.local(model.path)
      Storage.check!
      @registry = File.join(Storage.runtime, 'projects')
      @files.mkdir(@registry)
      @key = @files.digest((@source || "untitled-#{token}").downcase)
      @link = "#{@registry}/#{@key}.p4"
      locate
    end

    def locate
      if @source && @source.downcase.start_with?(@root.downcase + '/')
        folder = @source[(@root.size + 1)..].split('/').first
        @dir = @files.child(@root, folder)
        info = @files.read(file(INDEX))
        check(info['key'].is_a?(String) && info['key'].match?(/\A[a-f0-9]{64}\z/), 'PROJECT_CONFLICT')
        @link = "#{@registry}/#{info['key']}.p4"
        check(File.file?(@link), 'PROJECT_CONFLICT')
      end
      reload if File.file?(@link)
    end

    def reload
      @binding_data = @files.read(@link)
      found = @files.child(@root, @binding_data.fetch('folder'))
      unless File.exist?(found)
        # The user may rename a closed project within its approved root.
        # Only an exact match to the private index digest can rebind it.
        names = Dir.children(@root)
        check(names.size <= 500, 'PROJECT_CONFLICT')
        matches = names.filter_map do |name|
          folder = @files.child(@root, name)
          path = @files.child(folder, INDEX)
          folder if File.file?(path) && @files.hash_file(path) == @binding_data['index_hash']
        end
        check(matches.size == 1, 'PROJECT_CONFLICT')
        found = matches.first
        @binding_data['folder'] = File.basename(found)
      end
      check(!@dir || @dir.casecmp?(found), 'PROJECT_CONFLICT')
      @dir = found
      @index = @files.read(file(INDEX))
      check(@binding_data['id'] == @index['id'] && @binding_data['key'] == @index['key'] &&
            @binding_data['generation'] == @index['generation'] &&
            @binding_data['index_hash'] == @files.hash_file(file(INDEX)), 'PROJECT_CONFLICT')
      @source_path = @binding_data['source']
      check(@source_path.nil? || @files.digest(@source_path.downcase) == @index['key'], 'PROJECT_CONFLICT')
      verify(@index['baseline']) if @index['baseline']
      check(!@source_path || @files.hash_file(@source_path) == @index.dig('baseline', 'sha256'), 'PROJECT_CONFLICT')
      verify(@index.fetch('working'))
      self
    end

    def file(relative) = @files.child(@dir, relative)
    def now = Time.now.utc.iso8601(6)
    def tag = Time.now.utc.strftime('%Y%m%dT%H%M%SZ')
    def label = @index.fetch('label')
    def id = @index.fetch('id')

    def persist
      if @index['generation'].positive?
        check(@binding_data['index_hash'] == @files.hash_file(file(INDEX)), 'PROJECT_CONFLICT')
      end
      @index['generation'] += 1
      @files.write(file(INDEX), @index, replace: @index['generation'] > 1)
      @binding_data['generation'] = @index['generation']
      @binding_data['index_hash'] = @files.hash_file(file(INDEX))
      @files.write(@link, @binding_data, replace: @index['generation'] > 1)
    end

    def verify(record)
      path = file(record.fetch('file'))
      check(path.downcase.end_with?('.skp') && @files.hash_file(path) == record['sha256'] &&
            File.size(path) == record['bytes'] && record['bytes'] > 64, 'PROJECT_CONFLICT')
      path
    end

    def publish(rel, from: nil)
      stage = file("#{File.dirname(rel)}/.stage-#{SecureRandom.hex(12)}.skp")
      dest = file(rel)
      check(Dir.exist?(File.dirname(dest)), 'BACKUP_FAILED')
      @files.vacant!(stage)
      @files.vacant!(dest)
      if from
        hash = @files.hash_file(from)
        File.open(stage, 'wbx') do |io|
          IO.copy_stream(from, io)
          io.flush
          io.fsync
        end
        check(hash == @files.hash_file(stage) && hash == @files.hash_file(from), 'PROJECT_CONFLICT')
      else
        check(@model.equal?(Sketchup.active_model) && !@model.active_path, 'STALE_MODEL')
        success = @changes.saving_copy do
          @source ? @model.save_copy(stage) : @model.save_copy(stage, Sketchup::Model::VERSION_2021)
        rescue ArgumentError
          raise Fault, @source ? 'BACKUP_FAILED' : 'SNAPSHOT_UNAVAILABLE'
        end
        check(success || @source, 'SNAPSHOT_UNAVAILABLE')
        check(success && @model.path.tr('\\', '/').casecmp?(@source.to_s), 'BACKUP_FAILED')
      end
      data = { 'file' => rel, 'sha256' => @files.hash_file(stage), 'bytes' => File.size(stage),
               'utc' => now, 'native_reopen' => 'pending' }
      check(data['bytes'] > 64, 'BACKUP_FAILED')
      yield(data) if block_given?
      @files.publish(stage, dest)
      verify(data)
      data
    rescue SystemCallError, IOError
      raise Fault, 'BACKUP_FAILED'
    end

    def enroll(snapshot: false)
      check(!@model.active_path && @model.equal?(Sketchup.active_model), 'EDIT_CONTEXT')
      @files.lock("#{@registry}/enroll.lock") do
        locate
        if @index
          return status if working? || (!@source && @index['snapshot'] && !@model.modified?)
          return prepare_existing(snapshot)
        end
        dirty = @model.modified? || !@source
        check(!dirty || snapshot, 'SNAPSHOT_REQUIRED')
        uuid = SecureRandom.uuid
        name = @files.slug(@source ? File.basename(@source, '.*') : 'Untitled')
        folder = "#{name}__#{uuid[0, 8]}"
        @dir = @files.child(@root, folder)
        Dir.mkdir(@dir)
        FOLDERS.each { |part| Dir.mkdir(file(part)) }
        @source_path = @source
        @binding_data = { 'source' => @source, 'folder' => folder, 'id' => uuid, 'key' => @key }
        @index = { 'id' => uuid, 'key' => @key, 'label' => name, 'generation' => 0,
                   'created' => now, 'revisions' => [], 'backups' => [], 'head' => 0, 'work_no' => 0 }
        @index['baseline'] = publish("Original/#{name}__source.skp", from: @source) if @source
        @index['snapshot'] = snapshot_state if dirty
        new_work(@index['snapshot'] || @index['baseline'], 0)
        status
      end
    end

    def snapshot_state = publish("Original/#{label}__snapshot_#{tag}_#{SecureRandom.hex(4)}.skp")

    def new_work(record, parent)
      source = verify(record)
      loop do
        @index['work_no'] += 1
        rel = format('Working/%s__work_%03d.skp', label, @index['work_no'])
        next if File.exist?(file(rel))
        @index['working'] = publish(rel, from: source)
        break
      end
      @index.delete('dirty_token')
      @index['head'] = parent
      @index['started_from'] = record
      persist
    end

    def prepare_existing(snapshot)
      return status if @source_path && @source_path.casecmp?(@source.to_s) && !@model.modified?
      locked do
        check(!@index['pending'], 'RECOVERY_REQUIRED')
        if @model.modified? || !@source
          check(snapshot, 'SNAPSHOT_REQUIRED')
          parent = !@source || @source_path&.casecmp?(@source) ? 0 : immutable_entry.last
          @index['snapshot'] = snapshot_state.merge('parent' => parent)
          new_work(@index['snapshot'], parent)
        else
          entry, parent = immutable_entry
          new_work(entry, parent)
        end
        status
      end
    end

    def locked(&block)
      check(@index, 'WORKING_REQUIRED')
      @files.lock(file('Metadata/writer.lock')) do
        reload
        block.call
      end
    end

    def working?
      @index && @source && file(@index.dig('working', 'file')).casecmp?(@source)
    end

    def authorize!
      reload if @index
      check(working? && @model.equal?(Sketchup.active_model) &&
            @source.casecmp?(@files.local(@model.path)), 'WORKING_REQUIRED')
      check(!@model.active_path, 'EDIT_CONTEXT')
      self
    end

    def revision_path(n) = format('Revisions/%s_v%03d.skp', label, n)
    def manifest_path(n) = format('Metadata/revisions/v%03d.json', n)

    def report_path(n) = format('Reports/%s_v%03d_report.json', label, n)

    def next_number
      n = (@index['revisions'].last || 0) + 1
      n += 1 while File.exist?(file(revision_path(n))) || File.exist?(file(manifest_path(n))) ||
                   File.exist?(file(report_path(n)))
      n
    end

    def idle!
      return unless due? && @model.tools.active_tool_name == 'SelectionTool' && @files.foreground?
      locked do
        authorize!
        checkpoint! if due?
      end
    end

    def due?
      interval = @index.fetch('interval_minutes', 10)
      interval.positive? && @changes.dirty_at && TielSketch.now - @changes.dirty_at >= interval * 60 &&
        !@changes.transaction && !@model.active_path && @model.modified? && !@index['pending'] &&
        @changes.checkpoint_serial != @changes.serial
    end

    def checkpoint!
      check(!@changes.transaction && !@index['pending'], 'BUSY')
      return { state: 'UNCHANGED' } unless @model.modified? && @changes.checkpoint_serial != @changes.serial
      data = backup!(SecureRandom.hex(16), 'checkpoint')
      @changes.checkpoint_serial = @changes.serial
      data
    end

    def summary
      totals = {}
      FOLDERS.each do |part|
        sizes = Dir.children(file(part)).filter_map do |name|
          p = file("#{part}/#{name}")
          File.size(p) if File.file?(p)
        end
        totals[part] = { bytes: sizes.sum, count: sizes.size }
      end
      { totals: totals, bytes: totals.values.sum { |x| x[:bytes] },
        cleanup_preview: @index['backups'].map { |b| b.slice('file', 'bytes') }.last(50),
        automatic_pruning: false }
    end

    def status
      missing = @index && @index['dirty_token'] && @index['dirty_token'] != @token && working?
      state = working? ? 'WORKING_READY' : 'INSPECTION'
      state = 'RECOVERY_REQUIRED' if missing || (@index && @index['pending'])
      { pending: @index && @index['pending'], unsynced: !!(@index && @index['dirty_token']),
        state: state, root: @root, process_id: Process.pid,
        interval_minutes: @index && @index.fetch('interval_minutes', 10), project_id: @index && id, project: @dir, source: @index ? @source_path : @source,
        active_path: @source, working: @index && file(@index.dig('working', 'file')),
        baseline: @index && @index['baseline'], snapshot: @index && @index['snapshot'],
        parent: @index && @index['head'], latest: @index && @index['revisions'].last,
        modified: @model.modified?, active_context: !!@model.active_path }
    end
  end
end
