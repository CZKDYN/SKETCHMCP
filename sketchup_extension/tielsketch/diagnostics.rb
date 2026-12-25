# frozen_string_literal: true

module TielSketch
  class Diagnostics
    attr_reader :last_ok, :last_error

    def initialize
      @recent = []
    end

    def success(command, ms)
      @last_ok = Time.now.utc.iso8601
      @recent << { command: command, ms: ms.round(3) }
      @recent.shift if @recent.size > 12
    end

    def failure(code)
      @last_error = code
      return if @logged && TielSketch.now - @logged < 5
      @logged = TielSketch.now
      Storage.check!
      file = File.join(Storage.logs, 'bridge.log')
      return unless (Storage.GetFileAttributesW(Storage.wide(file)) & 0x400).zero? || !File.exist?(file)
      File.open(file, File.size?(file).to_i > 262_144 ? 'w' : 'a') do |log|
        log.puts("#{Time.now.utc.iso8601} #{code}")
      end
    rescue StandardError
      nil
    end

    def summary
      { last_success_utc: @last_ok, last_error: @last_error, commands: @recent.dup }
    end
  end
end
