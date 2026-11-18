# frozen_string_literal: true

require "json"
require "fileutils"
require "digest"
require "securerandom"
require_relative "signatures"

module Wf
  # The append-only event log and the content-addressed blob store.
  #
  #   <root>/lock                     flock held by the live runner
  #   <root>/blobs/<sha256>           immutable
  #   <root>/runs/<run>/events.jsonl  append-only, one JSON object per line
  class Store
    class Error < StandardError; end
    class Locked < Error; end

    BLOB_CAP = 256 * 1024
    INLINE_CAP = 4 * 1024

    attr_reader :root

    def self.default_root(env, invocation_dir)
      dir = env["WF_STATE_DIR"]
      dir && !dir.empty? ? File.expand_path(dir, invocation_dir) : File.join(invocation_dir, ".wf")
    end

    def initialize(root, clock:)
      @root = File.expand_path(root)
      @clock = clock
    end

    # Holds the state-directory lock for the duration of the block. A second
    # live run in the same directory is refused.
    def with_run_lock
      FileUtils.mkdir_p(@root)
      ignore = File.join(@root, ".gitignore")
      File.write(ignore, "*\n") unless File.exist?(ignore)
      File.open(lock_path, File::RDWR | File::CREAT, 0o644) do |f|
        raise Locked, "wf: a run is already live in this directory" unless f.flock(File::LOCK_EX | File::LOCK_NB)

        f.truncate(0)
        f.write("#{Process.pid}\n")
        f.flush
        @lock = f
        begin
          yield
        ensure
          @lock = nil
        end
      end
    end

    # Names the run this process's lock is held for: the lock file then reads
    # "<pid> <run>". Valid only inside with_run_lock, before the run's first
    # event, so readers can tell the live run from an older one that crashed.
    def claim(run)
      raise Error, "wf: claim needs the run lock" unless @lock

      @lock.truncate(0)
      @lock.rewind
      @lock.write("#{Process.pid} #{run}\n")
      @lock.flush
    end

    # The run the live runner holds the lock for, or nil when no process
    # holds it or the holder has not claimed a run (callers treat that as
    # "not this run").
    def live_run
      return nil unless File.exist?(lock_path)

      File.open(lock_path, File::RDONLY) do |f|
        got = f.flock(File::LOCK_SH | File::LOCK_NB)
        if got
          f.flock(File::LOCK_UN)
          return nil
        end
        f.read.split[1]
      end
    end

    # True while some process holds the run lock. flock locks belong to the
    # open file description, so this works from inside the runner process too.
    def live?
      return false unless File.exist?(lock_path)

      File.open(lock_path, File::RDONLY) do |f|
        got = f.flock(File::LOCK_SH | File::LOCK_NB)
        f.flock(File::LOCK_UN) if got
        !got
      end
    end

    # Why run is not the live one, or nil when it is.
    def not_live_reason(run)
      live = live_run
      return nil if run && live == run
      return "run #{run} is not live (the runner holds #{live})" if live
      return "run #{run} is not live (the runner holding #{lock_path} has not named its run)" if live?

      "the run is not live (no runner holds #{lock_path})"
    end

    # Appends one event and returns it (string keys). seq is assigned under an
    # exclusive flock on the log; the line is written in a single write. A
    # signer (key_id, sign(bytes)) signs the event as stored, seq and ts
    # included, so signing has to happen here, under the lock.
    def append(run, type:, author:, payload:, signer: nil)
      check_inline!(payload)
      path = events_path(run)
      FileUtils.mkdir_p(File.dirname(path))
      File.open(path, File::RDWR | File::CREAT | File::APPEND, 0o644) do |f|
        f.flock(File::LOCK_EX)
        last, good_size = last_complete_line(f)
        # A torn tail was never a committed event; drop it before appending.
        f.truncate(good_size) if good_size < f.size
        seq = last ? JSON.parse(last).fetch("seq") + 1 : 1
        event = {
          "seq" => seq, "id" => "#{run}:#{seq}", "run" => run, "ts" => @clock.now.utc.iso8601,
          "type" => type, "author" => author, "payload" => payload
        }
        if signer
          event = JSON.parse(JSON.generate(event)).merge("key_id" => signer.key_id)
          event["sig"] = signer.sign(Signatures.canonical(event))
        end
        line = JSON.generate(event)
        f.write("#{line}\n")
        f.flush
        JSON.parse(line)
      end
    rescue SystemCallError, IOError => e
      raise Error, "store append failed: #{e.message}"
    end

    # All complete events of a run. A partial final line is ignored.
    def events(run)
      path = events_path(run)
      return [] unless File.exist?(path)

      data = File.read(path, encoding: "UTF-8")
      lines = data.split("\n", -1)
      lines.pop # either "" after the final newline, or a torn tail
      lines.each_with_index.map do |line, i|
        JSON.parse(line)
      rescue JSON::ParserError
        raise Error, "#{path}:#{i + 1}: corrupt event line"
      end
    end

    def runs
      dir = File.join(@root, "runs")
      return [] unless Dir.exist?(dir)

      Dir.children(dir).select { |r| File.exist?(events_path(r)) }.sort
    end

    # The run whose first event is newest.
    def latest_run
      runs.max_by { |r| [events(r).first&.fetch("ts", "") || "", r] }
    end

    def put_blob(text)
      data = text.to_s.b
      raise Error, "blob is #{data.bytesize} bytes; the cap is #{BLOB_CAP}" if data.bytesize > BLOB_CAP

      sha = Digest::SHA256.hexdigest(data)
      path = blob_path(sha)
      return sha if File.exist?(path)

      FileUtils.mkdir_p(File.dirname(path))
      tmp = "#{path}.tmp-#{Process.pid}-#{SecureRandom.hex(4)}"
      File.binwrite(tmp, data)
      File.rename(tmp, path)
      sha
    rescue SystemCallError, IOError => e
      raise Error, "blob write failed: #{e.message}"
    end

    def blob(sha)
      raise Error, "bad blob ref #{sha.inspect}" unless sha.is_a?(String) && sha.match?(/\A[0-9a-f]{64}\z/)

      File.read(blob_path(sha), encoding: "UTF-8")
    rescue Errno::ENOENT
      raise Error, "blob #{sha} not found"
    end

    def blob_path(sha) = File.join(@root, "blobs", sha)
    def events_path(run) = File.join(@root, "runs", run, "events.jsonl")
    def lock_path = File.join(@root, "lock")

    private

    # Event payloads stay small; anything big belongs in a blob (<name>_ref).
    def check_inline!(value, key = "payload")
      case value
      when Hash then value.each { |k, v| check_inline!(v, k) }
      when Array then value.each { |v| check_inline!(v, key) }
      when String
        if value.bytesize > INLINE_CAP
          raise Error, "payload field #{key} is #{value.bytesize} bytes; store it as a blob (#{key}_ref)"
        end
      end
    end

    # Returns [last complete line or nil, byte size up to and including its newline].
    def last_complete_line(f)
      size = f.size
      return [nil, 0] if size.zero?

      chunk = 8192
      loop do
        start = [size - chunk, 0].max
        f.seek(start)
        data = f.read(size - start)
        nl = data.rindex("\n")
        if nl.nil?
          return [nil, 0] if start.zero?

          chunk *= 2
          next
        end
        good = start + nl + 1
        prev = nl.positive? ? data.rindex("\n", nl - 1) : nil
        return [data[(prev + 1)...nl], good] if prev
        return [data[0...nl], good] if start.zero?

        chunk *= 2
      end
    end
  end
end
