# frozen_string_literal: true

module TielSketch
  # The trusted boundary is a single random filename in the verified private directory.
  module Capture
    MAX = 16 * 1024 * 1024
    module_function

    def validate(p)
      width, height, quality = p.values_at('width', 'height', 'quality')
      ok = [width, height].all? { |n| n.is_a?(Integer) && n.between?(128, 4096) } &&
           width * height <= 8_847_360 && quality.is_a?(Integer) && quality.between?(1, 100) &&
           %w[PNG JPEG].include?(p['format']) && !(p['transparent'] && p['format'] == 'JPEG') &&
           %w[transparent antialias].all? { |k| [true, false].include?(p[k]) } &&
           p['capture_id'].is_a?(String) && /\A[a-f0-9]{32}\z/.match?(p['capture_id'])
      raise Fault, 'INVALID_ARGUMENT' unless ok
    end

    def export(view, p)
      validate(p)
      Storage.check!
      suffix = p['format'] == 'PNG' ? 'png' : 'jpg'
      file = "view-#{p['capture_id']}.#{suffix}"
      path = File.expand_path(File.join(Storage.runtime, file)).encode('UTF-8')
      raise Fault, 'DUPLICATE' if File.exist?(path) || File.symlink?(path)
      options = { filename: path, width: p['width'], height: p['height'],
                  antialias: p['antialias'], transparent: p['transparent'] }
      options[:compression] = p['quality'] / 100.0 if suffix == 'jpg'
      t = TielSketch.now
      view.refresh
      ok = view.write_image(options)
      raise Fault, 'EXPORT_FAILED' unless ok && File.file?(path) && !File.symlink?(path)
      bytes = File.size(path)
      raise Fault, 'EXPORT_FAILED' if bytes.zero?
      raise Fault, 'TOO_LARGE' if bytes > MAX
      { capture_id: p['capture_id'], captured_utc: Time.now.utc.iso8601(6),
        bytes: bytes, export_ms: ((TielSketch.now - t) * 1000).round(3),
        sha256: OpenSSL::Digest::SHA256.file(path).hexdigest }
    rescue Fault
      raise
    rescue StandardError
      raise Fault, 'EXPORT_FAILED'
    end
  end
end
