# frozen_string_literal: true

require "json"
require "digest"
require "fileutils"
require "securerandom"

module Wf
  class Daemon
    # The runs the daemon holds (D2): one JSON file per run under <d>/held/,
    # {"run", "root", "dir", "project", "workflow", "env", "since", "pid",
    # "log"}, each written atomically (tmp + rename). An entry outlives a
    # crashed child: it is what recovery reads (slice 08). Callers serialize
    # writes (the daemon's Mutex); reads may race them safely.
    class Registry
      def initialize(dir)
        @dir = dir
      end

      # <first 16 hex of sha256(root)>-<run>, as Projects#note names roots.
      def self.key(root, run) = "#{Digest::SHA256.hexdigest(root)[0, 16]}-#{run}"
      def key(root, run) = Registry.key(root, run)

      # Writes entry and returns its key.
      def put(entry)
        key = key(entry.fetch("root"), entry.fetch("run"))
        write(key, entry.except("key"))
        key
      end

      def update(key, **fields)
        entry = get(key) or return nil
        write(key, entry.except("key").merge(fields.transform_keys(&:to_s)))
      end

      # The entry under key, with its "key", or nil.
      def get(key)
        read(path(key))
      end

      def delete(key) = FileUtils.rm_f(path(key))

      # Every entry, each with its "key".
      def all
        Dir.glob(File.join(@dir, "*.json")).sort.filter_map { |f| read(f) }
      end

      private

      def path(key) = File.join(@dir, "#{key}.json")

      def read(file)
        JSON.parse(File.read(file)).merge("key" => File.basename(file, ".json"))
      rescue Errno::ENOENT, JSON::ParserError
        nil
      end

      def write(key, entry)
        FileUtils.mkdir_p(@dir, mode: 0o700)
        tmp = File.join(@dir, ".#{key}.tmp-#{SecureRandom.hex(4)}")
        File.write(tmp, "#{JSON.generate(entry)}\n")
        File.rename(tmp, path(key))
        entry
      end
    end
  end
end
