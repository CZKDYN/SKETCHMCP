# frozen_string_literal: true

require 'socket'
require 'json'
require 'securerandom'
require 'openssl'
require 'time'
require 'fiddle/import'

module TielSketch
  VERSION = '0.9.0rc1' unless const_defined?(:VERSION, false)
  PROTOCOL = '1.0'
  REQUEST_CAP = 256 * 1024
  RESPONSE_CAP = 1024 * 1024
  TICK = 0.05

  class Fault < StandardError
  end

  def self.now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  # Windows 11 x64. Read security descriptors only. Setup provisions the DACL.
  module Storage
    extend Fiddle::Importer
    dlload 'advapi32.dll', 'kernel32.dll'
    extern 'int GetFileSecurityW(void*, unsigned long, void*, unsigned long, void*)'
    extern 'int ConvertSecurityDescriptorToStringSecurityDescriptorW(void*, int, int, void*, void*)'
    extern 'int ConvertSidToStringSidW(void*, void*)'
    extern 'int OpenProcessToken(void*, int, void*)'
    extern 'int GetTokenInformation(void*, int, void*, int, void*)'
    extern 'void* GetCurrentProcess()'
    extern 'unsigned long GetFileAttributesW(void*)'
    extern 'void* LocalFree(void*)'
    extern 'int CloseHandle(void*)'

    def self.wide(str)
      (str + "\0").encode('UTF-16LE')
    end

    def self.win_string
      out = "\0".b * 8
      raise Fault, 'INSECURE_STORAGE' if yield(out).zero?
      pointer = Fiddle::Pointer.new(out.unpack1('Q'))
      text = +''
      pos = 0
      while (char = pointer[pos, 2].unpack1('v')) != 0 && pos < 4096
        text << char
        pos += 2
      end
      text
    ensure
      LocalFree(pointer) if pointer
    end

    def self.user_sid
      handle = "\0".b * 8
      raise Fault, 'INSECURE_STORAGE' if OpenProcessToken(GetCurrentProcess(), 8, handle).zero?
      token = handle.unpack1('Q')
      data = "\0".b * 512
      raise Fault, 'INSECURE_STORAGE' if GetTokenInformation(token, 1, data, data.size, "\0".b * 4).zero?
      win_string { |out| ConvertSidToStringSidW(data.unpack1('Q'), out) }
    ensure
      CloseHandle(token) if token
    end

    def self.verify(path, sid)
      name = wide(path)
      raise Fault, 'INSECURE_STORAGE' unless (GetFileAttributesW(name) & 0x400).zero?
      data = "\0".b * 8192
      raise Fault, 'INSECURE_STORAGE' if GetFileSecurityW(name, 5, data, data.size, "\0".b * 4).zero?
      sddl = win_string { |out| ConvertSecurityDescriptorToStringSecurityDescriptorW(data, 1, 5, out, 0) }
      raise Fault, 'INSECURE_STORAGE' unless sddl == "O:#{sid}D:P(A;OICI;FA;;;#{sid})"
    end

    def self.root
      File.join(ENV.fetch('LOCALAPPDATA'), 'TielSketch')
    end

    def self.runtime
      File.join(root, 'runtime')
    end

    def self.logs
      File.join(root, 'logs')
    end

    def self.check!
      sid = user_sid
      [root, runtime, logs].each { |path| verify(path, sid) }
    end
  end
end
