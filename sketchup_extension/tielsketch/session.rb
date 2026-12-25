# frozen_string_literal: true

module TielSketch
  # A peer advances only during a UI tick. Never block waiting for a delimiter.
  class Session
    attr_reader :id
    UUID = /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/
    FIELDS = %w[v id instance session command params budget_ms model revision].freeze

    def initialize(client, epoch, secret, dispatcher, diag)
      @client, @epoch, @dispatcher, @diag = client, epoch, dispatcher, diag
      @wire = Wire.new(epoch, secret)
      @id = @wire.session
      @input = +''.b
      @output = +''.b
      @seen = {}
      @phase = :hello
      @last = TielSketch.now
    end

    def connected?
      @phase == :active
    end

    def close
      @dispatcher.revoke(@id)
    ensure
      @client.close unless @client.closed?
    end

    def tick(occupied)
      now = TielSketch.now
      raise Fault, 'STALE_SESSION' if now - @last > (connected? ? 300 : 3)
      raise Fault, 'TIMEOUT' if @partial && now - @partial > 5
      raise Fault, 'TIMEOUT' if @writing && now - @writing > 5
      return flush unless @output.empty?
      return false if @phase == :reject
      if @job
        return false if @client.recv_nonblock(1, Socket::MSG_PEEK, exception: false) == ''
        advance
      else
        bytes = @client.read_nonblock(65_536, exception: false)
        return false if bytes.nil?
        if bytes != :wait_readable
          @partial ||= now
          @input << bytes
        end
        consume(occupied) if @input.bytesize >= 4
      end
      flush
    end

    def flush
      return true if @output.empty?
      @writing ||= TielSketch.now
      n = @client.write_nonblock(@output.byteslice(0, 65_536), exception: false)
      @output.slice!(0, n) if n.is_a?(Integer)
      @writing = nil if @output.empty?
      true
    end

    def consume(occupied)
      n = @input.unpack1('N')
      raise Fault, 'TOO_LARGE' unless n.between?(1, connected? ? REQUEST_CAP : 4096)
      return if @input.bytesize < 4 + n
      # Single-flight. Pipelining across the authentication boundary is forbidden.
      raise Fault, 'PROTOCOL_ERROR' unless @input.bytesize == 4 + n
      body = @input.byteslice(4, n)
      @input.clear
      @partial = nil
      case @phase
      when :hello
        @output = @wire.challenge(body)
        @phase = :proof
      when :proof
        @wire.authenticate(body)
        intro = { v: PROTOCOL, session: @id, instance: @epoch }
        if occupied
          @output = @wire.wrap(intro.merge(error: 'BUSY'))
          @phase = :reject
        else
          @phase = :active
          @output = @wire.wrap(intro.merge(@dispatcher.identity).merge(
            mode: 'read_only', commands: Dispatcher::COMMANDS, extension_version: VERSION,
            ruby: RUBY_VERSION, sketchup: Sketchup.version, request_cap: REQUEST_CAP, response_cap: RESPONSE_CAP
          ))
        end
      when :active
        start(@wire.unwrap(body))
      end
      @last = TielSketch.now
    end

    def start(req)
      raise Fault, 'STALE_SESSION' unless req['session'] == @id && req['instance'] == @epoch
      raise Fault, 'VERSION_MISMATCH' unless req['v'] == PROTOCOL
      raise Fault, 'PROTOCOL_ERROR' unless req['id'].is_a?(String) && UUID.match?(req['id'])
      @reply = { v: PROTOCOL, id: req['id'], instance: @epoch, session: @id }
      raise Fault, 'STALE_SESSION' if @seen.size >= 10_000
      return error('DUPLICATE') if @seen.key?(req['id'])
      @seen[req['id']] = true
      budget = req['budget_ms']
      unless (req.keys - FIELDS).empty? && budget.is_a?(Integer) && budget.between?(1, 30_000)
        return error('INVALID_ARGUMENT')
      end
      @command = req['command']
      @started = TielSketch.now
      @deadline = @started + budget / 1000.0
      if Contract::WRITES.include?(@command) || Visual::COMMANDS.include?(@command) || Dispatcher::PROJECT.include?(@command)
        @write = req
      else
        @job = Fiber.new { @dispatcher.read(req) }
      end
      advance
    end

    def advance
      raise Fault, 'TIMEOUT' if TielSketch.now >= @deadline
      if @write
        req, @write = @write, nil
        result = @dispatcher.read(req)
      else
        result = @job.resume
        return if @job.alive?
      end
      @job = nil
      raise Fault, 'TIMEOUT' if !Contract::WRITES.include?(@command) && !Visual::COMMANDS.include?(@command) && !Dispatcher::PROJECT.include?(@command) && TielSketch.now >= @deadline
      @output = @wire.wrap(@reply.merge(@dispatcher.identity).merge(ok: true, result: result))
      @diag.success(@command, (TielSketch.now - @started) * 1000)
    rescue Fault => e
      source = e.backtrace_locations.find { |loc| loc.path.end_with?('primitives.rb', 'contract.rb', 'resources.rb', 'engine.rb', 'measurements.rb', 'transforms.rb', 'workspace.rb', 'projects.rb', 'revisions.rb', 'plan.rb', 'occurrences.rb', 'project_files.rb') }
      @diag.failure("#{e.message} #{File.basename(source.path)} #{source.lineno}") if source
      error(e.message)
    rescue StandardError => e
      location = e.backtrace_locations.find { |l| l.path.tr('\\', '/').include?('/tielsketch/') }
      @diag.failure("HOST_ERROR #{e.class} #{File.basename(location.path)} #{location.lineno}") if location
      error('HOST_ERROR')
    end

    def error(code)
      @job = @write = nil
      @diag.failure(code)
      @output = @wire.wrap(@reply.merge(ok: false, error: code))
    end
  end
end
