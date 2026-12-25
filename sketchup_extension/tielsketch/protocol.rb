# frozen_string_literal: true

module TielSketch
  class Wire
    class UniqueHash < Hash
      def []=(key, value)
        raise Fault, 'PROTOCOL_ERROR' if key?(key)
        super
      end
    end

    def initialize(instance, key)
      @instance = instance
      @key = key
      @sent = @received = 0
      @session = SecureRandom.hex(16)
    end

    attr_reader :session

    def parse(bytes)
      bytes.force_encoding(Encoding::UTF_8)
      raise Fault, 'PROTOCOL_ERROR' unless bytes.valid_encoding?
      obj = JSON.parse(bytes, max_nesting: 16, object_class: UniqueHash, create_additions: false)
      raise Fault, 'PROTOCOL_ERROR' unless obj.is_a?(Hash)
      obj
    end

    def binary(s, n)
      raise Fault, 'PROTOCOL_ERROR' unless s.is_a?(String) && s.match?(/\A[0-9a-f]{#{n * 2}}\z/)
      [s].pack('H*')
    end

    def mac(bytes)
      OpenSSL::HMAC.digest('SHA256', @key, bytes)
    end

    def challenge(bytes)
      msg = parse(bytes)
      raise Fault, 'VERSION_MISMATCH' unless msg['v'] == PROTOCOL && msg['instance'] == @instance
      nonce = SecureRandom.random_bytes(32)
      @transcript = 'TielSketch/1'.b + binary(@instance, 16) + binary(msg['client'], 16) +
                    binary(msg['nonce'], 32) + nonce + binary(@session, 16)
      data = JSON.generate(v: PROTOCOL, session: @session, nonce: nonce.unpack1('H*'),
                           proof: mac('server' + @transcript).unpack1('H*')).b
      [data.bytesize].pack('N') + data
    end

    def authenticate(bytes)
      proof = binary(parse(bytes)['proof'], 32)
      raise Fault, 'AUTH_FAILED' unless OpenSSL.fixed_length_secure_compare(proof, mac('client' + @transcript))
    end

    def wrap(obj)
      raw = JSON.generate(obj, max_nesting: 16).b
      size = raw.bytesize + 40
      raise Fault, 'TOO_LARGE' if size > RESPONSE_CAP
      header = [size].pack('N')
      seq = [@sent += 1].pack('Q>')
      tag = mac('frame'.b + @transcript + "\x01".b + header + seq + raw)
      header + seq + tag + raw
    end

    def unwrap(body)
      raise Fault, 'PROTOCOL_ERROR' unless body.bytesize > 40
      seq, tag, raw = body.unpack('a8a32a*')
      expected = mac('frame'.b + @transcript + "\x00".b + [body.bytesize].pack('N') + seq + raw)
      raise Fault, 'AUTH_FAILED' unless OpenSSL.fixed_length_secure_compare(tag, expected)
      raise Fault, 'PROTOCOL_ERROR' unless seq.unpack1('Q>') == (@received += 1)
      parse(raw)
    end
  end
end
