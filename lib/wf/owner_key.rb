# frozen_string_literal: true

require "openssl"
require "digest"
require "fileutils"

module Wf
  # The owner's ed25519 key pair, under $XDG_STATE_HOME/wf/owner/ (never in
  # the repo or a run directory). The private key file is mode 0600.
  class OwnerKey
    class Error < StandardError; end

    FILE = "key.pem"

    def self.dir(env)
      base = env["XDG_STATE_HOME"]
      base = File.join(Dir.home, ".local", "state") if base.nil? || base.empty?
      File.join(base, "wf", "owner")
    end

    def self.init!(dir)
      path = File.join(dir, FILE)
      raise Error, "wf: an owner key already exists at #{path}" if File.exist?(path)

      FileUtils.mkdir_p(dir, mode: 0o700)
      key = OpenSSL::PKey.generate_key("ED25519")
      File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |f| f.write(key.private_to_pem) }
      new(key)
    end

    # nil when no key has been created.
    def self.load(dir)
      path = File.join(dir, FILE)
      return nil unless File.exist?(path)

      new(OpenSSL::PKey.read(File.read(path)))
    rescue OpenSSL::PKey::PKeyError => e
      raise Error, "wf: cannot read the owner key #{path}: #{e.message}"
    end

    # The base64 raw public key, as principal.bound records it.
    def self.verify(public_key, sig, bytes)
      key = OpenSSL::PKey.new_raw_public_key("ED25519", unpack64(public_key))
      key.verify(nil, unpack64(sig), bytes)
    rescue ArgumentError, OpenSSL::PKey::PKeyError
      false
    end

    def self.key_id_for(public_key) = Digest::SHA256.hexdigest(unpack64(public_key))[0, 16]

    # Strict base64; raises ArgumentError on anything else.
    def self.unpack64(text) = text.to_s.unpack1("m0")

    def initialize(key)
      @key = key
    end

    def public_key = [@key.raw_public_key].pack("m0")
    def key_id = self.class.key_id_for(public_key)
    def sign(bytes) = [@key.sign(nil, bytes)].pack("m0")
  end
end
