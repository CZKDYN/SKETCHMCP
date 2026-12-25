# frozen_string_literal: true

module TielSketch
  class Bridge
    attr_reader :diag, :epoch

    def initialize
      @diag = Diagnostics.new
      @dispatcher = Dispatcher.new(@diag)
      @peers = []
    end

    def start
      return if @timer || @busy
      @emergency = false
      Storage.check!
      @listener = TCPServer.new('127.0.0.1', 0)
      @listener.listen(4)
      @epoch = SecureRandom.hex(16)
      @secret = SecureRandom.random_bytes(32)
      @key_path = File.join(Storage.runtime, "#{@epoch}.key")
      @descriptor = File.join(Storage.runtime, "#{@epoch}.json")
      File.open(@key_path, 'wbx') { |file| file.write(@secret) }
      data = JSON.generate(v: PROTOCOL, instance: @epoch, pid: Process.pid, port: @listener.addr[1],
                           started: Time.now.utc.iso8601)
      File.open(@descriptor + '.tmp', 'wbx') { |file| file.write(data) }
      File.rename(@descriptor + '.tmp', @descriptor)
      @heartbeat = TielSketch.now
      @timer = UI.start_timer(TICK, true) { tick }
      raise Fault, 'TIMER_FAILED' unless @timer
      @failed = false
    rescue StandardError => e
      fail_bridge(e)
    end

    def fail_bridge(e)
      @diag.failure(e.is_a?(Fault) ? e.message : 'START_OR_IO_ERROR')
      stop
      @failed = true
    end

    def active
      @peers.find(&:connected?)
    end

    def mode
      active ? @dispatcher.mode(active.id) : 'DISCONNECTED'
    end

    def toggle(disposable = false)
      return false unless active && Sketchup.active_model
      @dispatcher.toggle(active.id, disposable)
      Sketchup.status_text = "TielSketch MCP | #{mode}"
      true
    end

    def visual?
      active && @dispatcher.visual?(active.id)
    end

    def toggle_visual
      return false unless active && Sketchup.active_model
      @dispatcher.toggle_visual(active.id)
      Sketchup.status_text = "TielSketch | Camera and viewport #{visual? ? 'ON' : 'OFF'} | #{mode}"
      true
    end

    def arm
      active && @dispatcher.arm(active.id)
    end

    def emergency_stop
      @emergency = true
      stop unless @busy
    end

    def panel_state
      return { status: 'Stopping' } if @busy && @emergency
      return if @busy
      peer = active
      binding = peer ? @dispatcher.permissions(peer.id) : {}
      model = Sketchup.active_model
      title = model&.title.to_s
      title = model ? 'Untitled' : 'No model' if title.empty?
      binding.merge(status: status, title: title.scrub.gsub(/[[:cntrl:]]/, ' ')[0, 160],
                    saved: model && !model.path.empty?, modified: model && model.modified?,
                    audit: Dispatcher::AUDIT_ONLY, instance: @epoch&.slice(0, 8),
                    session: peer&.id&.slice(0, 8), model: binding[:model]&.slice(0, 8),
                    version: VERSION, host: Sketchup.version, success: @diag.last_ok,
                    error: @diag.last_error.to_s[/\A[A-Z_]+/])
    end

    def status
      return 'Emergency stop' if @emergency
      return 'Error' if @failed
      return 'Disconnected' unless @timer
      active ? 'Connected' : 'Connecting (waiting for Codex)'
    end

    def tick
      return if @busy || !@listener
      @busy = true
      begin
        if TielSketch.now - @heartbeat > 5
          Storage.check!
          File.utime(Time.now, Time.now, @descriptor)
          @heartbeat = TielSketch.now
        end
        if @peers.size < 4
          sock = @listener.accept_nonblock(exception: false)
          @peers << Session.new(sock, @epoch, @secret, @dispatcher, @diag) unless sock == :wait_readable
        end
        @peers.dup.each do |peer|
          break if @emergency
          next if service(peer)
          peer.close
          @peers.delete(peer)
        end
        @dispatcher.idle(active.id) if !@emergency && active
      rescue StandardError => e
        fail_bridge(e)
      ensure
        @busy = false
        stop if @emergency && @listener
      end
    end

    def service(peer)
      peer.tick(active && active != peer)
    rescue Fault => e
      @diag.failure(e.message)
      false
    rescue IOError, SystemCallError
      false
    rescue JSON::ParserError, EncodingError
      @diag.failure('PROTOCOL_ERROR')
      false
    rescue StandardError
      @diag.failure('PEER_ERROR')
      false
    end

    def invalidate_model
      @dispatcher.detach
    end

    def stop
      timer, @timer = @timer, nil
      listener, @listener = @listener, nil
      peers, @peers = @peers, []
      cleanup { UI.stop_timer(timer) } if timer
      cleanup { listener.close } if listener
      peers.each { |peer| cleanup { peer.close } }
      cleanup { @dispatcher.detach }
      @secret = @epoch = nil
      [@descriptor, @key_path, @descriptor && @descriptor + '.tmp'].compact.each do |file|
        File.delete(file) if File.file?(file)
      rescue SystemCallError
        @diag.failure('CLEANUP_ERROR')
      end
      @descriptor = @key_path = nil
      @failed = false
    end

    def cleanup
      yield
    rescue StandardError
      @diag.failure('CLEANUP_ERROR')
    end

    def self_test
      return 'Choose Connect first.' unless @listener
      Storage.check!
      raise Fault, 'LISTENER_ERROR' unless @listener.addr[3] == '127.0.0.1' && @timer
      active ? 'Listener healthy. Authenticated client present.' : 'Listener healthy. Run ping in Codex to test both directions.'
    rescue StandardError
      'Local listener or private storage check failed.'
    end
  end
end
