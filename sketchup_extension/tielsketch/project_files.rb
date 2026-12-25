# frozen_string_literal: true

module TielSketch
  module ProjectFiles
    extend Fiddle::Importer
    dlload 'shell32.dll', 'kernel32.dll', 'user32.dll'
    extern 'int SHGetFolderPathW(void*, int, void*, unsigned long, void*)'
    extern 'unsigned int GetDriveTypeW(void*)'
    extern 'int MoveFileExW(void*, void*, unsigned long)'
    extern 'void* GetActiveWindow()'
    extern 'void* GetForegroundWindow()'
    extern 'void* GetWindow(void*, unsigned int)'
    extern 'int IsWindowEnabled(void*)'
    extend self

    def foreground?
      hwnd = GetActiveWindow()
      !hwnd.null? && GetForegroundWindow().to_i == hwnd.to_i &&
        GetWindow(hwnd, 4).null? && IsWindowEnabled(hwnd) != 0
    end

    def digest(bytes) = OpenSSL::Digest::SHA256.hexdigest(bytes)
    def fail!(code = 'PROJECT_CONFLICT') = raise(Fault, code)
    def local(path)
      fail! unless path.is_a?(String) && path.tr('\\', '/').match?(%r{\A[A-Za-z]:/[^:]+$})
      absolute = File.expand_path(path).encode('UTF-8')
      fail!('UNSAFE_ROOT') unless GetDriveTypeW(Storage.wide(absolute[0, 3])) == 3
      fail!('UNSAFE_ROOT') if absolute.encode('UTF-16LE').bytesize > 494
      cursor = absolute
      loop do
        attr = Storage.GetFileAttributesW(Storage.wide(cursor))
        fail!('UNSAFE_ROOT') if (attr != 0xffffffff && !(attr & 0x400).zero?) || File.symlink?(cursor)
        parent = File.dirname(cursor)
        break if parent == cursor
        cursor = parent
      end
      absolute
    end

    def mkdir(path)
      path = local(path)
      Dir.mkdir(path) unless Dir.exist?(path)
      local(path)
    end

    def root
      buf = "\0".b * 1040
      fail!('UNSAFE_ROOT') unless SHGetFolderPathW(0, 5, 0, 0, buf).zero?
      docs = buf.force_encoding('UTF-16LE').encode('UTF-8').split("\0").first
      config = File.join(Storage.runtime, 'workspace-root.txt')
      path = File.file?(config) ? File.read(local(config), encoding: 'UTF-8').strip : "#{docs}/TielSketch_Projects"
      fail!('UNSAFE_ROOT') if path.match?(%r{(?:OneDrive|Dropbox|Google Drive|iCloudDrive)}i)
      mkdir(path)
    end

    def slug(s)
      name = s.gsub(/[<>:"\/\\|?*\x00-\x1f]/, '_').strip[0, 40].sub(/[. ]+\z/, '')
      name = 'Project' if name.empty?
      reserved?(name) ? "_#{name}" : name
    end

    def reserved?(s) = s.match?(/\A(?:con|prn|aux|nul|com[1-9¹²³]|lpt[1-9¹²³])(?:\.|\z)/i)

    def child(base, rel)
      fail! unless rel.is_a?(String) && !rel.empty? && rel.split('/', -1).all? do |s|
        !s.empty? && !reserved?(s) && !s.match?(/[<>:"\\|?*\x00-\x1f]|[. ]\z/)
      end
      path = local(File.join(base, rel))
      fail! unless path.downcase.start_with?(base.downcase + '/')
      path
    end

    def hash_file(path)
      fail! unless File.file?(local(path)) && File.stat(path).nlink == 1
      OpenSSL::Digest::SHA256.file(path).hexdigest
    end

    def vacant!(path)
      fail!('NAME_CONFLICT') if File.exist?(local(path)) || File.symlink?(path)
    end

    def publish(temp, path, replace: false)
      vacant!(path) unless replace
      fail!('PROJECT_CONFLICT') if MoveFileExW(Storage.wide(local(temp)), Storage.wide(local(path)), replace ? 9 : 8).zero?
    end

    def write(path, data, replace: false)
      tmp = "#{path}.#{SecureRandom.hex(5)}.tmp"
      payload = JSON.generate(data)
      File.open(local(tmp), 'wbx') do |f|
        f.write(JSON.generate('hash' => digest(payload), 'data' => data))
        f.flush
        f.fsync
      end
      publish(tmp, path, replace: replace)
    end

    def read(path)
      fail! unless File.file?(local(path)) && File.stat(path).nlink == 1 && File.size(path) <= 8_388_608
      obj = JSON.parse(File.binread(path))
      fail! unless obj.is_a?(Hash) && obj['data'].is_a?(Hash) && digest(JSON.generate(obj['data'])) == obj['hash']
      obj['data']
    rescue JSON::ParserError, SystemCallError
      fail!
    end

    def lock(path)
      File.open(local(path), 'a+b') do |io|
        fail!('BUSY') unless io.flock(File::LOCK_EX | File::LOCK_NB)
        yield
      end
    end
  end
end
