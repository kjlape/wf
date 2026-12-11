# frozen_string_literal: true

require "json"
require "fileutils"
require "digest"
require "securerandom"
require_relative "signatures"

module Wf
  # The append-only event log and the content-addressed blob store.
  #
  #   <root>/runs/<run>/lock          flock held by the run's live runner
  #   <root>/lock                     the old directory lock (read only)
  #   <root>/blobs/<sha256>           immutable
  #   <root>/runs/<run>/events.jsonl  append-only, one JSON object per line
  class Store
    class Error < StandardError; end
    class Locked < Error; end
    class Moved < Error; end

    BLOB_CAP = 256 * 1024
    INLINE_CAP = 4 * 1024

    attr_reader :root

    def initialize(root, clock:)
      @root = File.expand_path(root)
      @clock = clock
    end

    # Claims a new run and holds its lock for the block, yielding the run id.
    # An id is claimed by creating runs/<id>/ (mkdir is atomic: EEXIST means
    # another runner has it), then the run's lock, runs/<id>/lock, is held
    # until the block returns. Refused while a runner from before per-run
    # locks holds <state>/lock, so old and new runners never mix. A block
    # that raises before the run's first event (a refusal) takes the
    # directory with it.
    # detach: the runner traps the detach signal, and its lock says so
    # (#hold).
    def claim_run(ids, detach: false)
      prepare_root
      raise Locked, "wf: a run is already live in this directory" if held?(lock_path)
      10.times do
        id = ids.next
        next if Dir.exist?(run_dir(id))

        begin
          Dir.mkdir(run_dir(id))
        rescue Errno::EEXIST
          next
        end
        # The directory is ours, so only a reader's brief shared lock can be
        # in the way: wait for it rather than fail.
        begin
          return hold(id, wait: true, detach: detach) { yield id }
        rescue StandardError
          FileUtils.rm_rf(run_dir(id)) unless File.exist?(events_path(id))
          raise
        end
      end
      raise Error, "wf: could not generate an unused run id"
    end

    # Holds an existing run's lock for the block, as its runner would.
    # Raises Locked when some process already holds it.
    def hold_run(run, detach: false, &)
      FileUtils.mkdir_p(run_dir(run))
      hold(run, wait: false, detach: detach, &)
    end

    # True while some process holds the run's lock (or, for a runner from
    # before per-run locks, holds <state>/lock and names this run). flock
    # locks belong to the open file description, so this works from inside
    # the runner process too.
    def live?(run)
      return false if run.nil? || run.empty?

      held?(run_lock_path(run)) || old_lock_run == run
    end

    # Every run whose lock is held, sorted.
    def live_runs
      dir = File.join(@root, "runs")
      held = Dir.exist?(dir) ? Dir.children(dir).select { |r| held?(run_lock_path(r)) } : []
      [*held, *old_lock_run].uniq.sort
    end

    # Why run is not live, or nil when it is.
    def not_live_reason(run)
      return nil if live?(run)

      "#{run ? "run #{run}" : "the run"} is not live (no runner holds its lock)"
    end

    # Appends one event and returns it (string keys). seq is assigned under an
    # exclusive flock on the log; the line is written in a single write. A
    # signer (key_id, sign(bytes)) signs the event as stored, seq and ts
    # included, so signing has to happen here, under the lock. after: the seq
    # the log must still end at, else nothing is appended and Moved is raised.
    def append(run, type:, author:, payload:, signer: nil, after: nil)
      check_inline!(payload)
      path = events_path(run)
      FileUtils.mkdir_p(File.dirname(path))
      File.open(path, File::RDWR | File::CREAT | File::APPEND, 0o644) do |f|
        f.flock(File::LOCK_EX)
        last, good_size = last_complete_line(f)
        # A torn tail was never a committed event; drop it before appending.
        f.truncate(good_size) if good_size < f.size
        seq = last ? JSON.parse(last).fetch("seq") + 1 : 1
        raise Moved, "run #{run}'s log is past ##{after}" if after && seq != after + 1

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
    def run_lock_path(run) = File.join(run_dir(run), "lock")
    # The directory lock runners took before per-run locks; read, never taken.
    def lock_path = File.join(@root, "lock")

    private

    def run_dir(run) = File.join(@root, "runs", run)

    def prepare_root
      FileUtils.mkdir_p(File.join(@root, "runs"))
      ignore = File.join(@root, ".gitignore")
      File.write(ignore, "*\n") unless File.exist?(ignore)
    end

    # How long a lock taker waits out the shared locks of liveness checks.
    PROBE_PATIENCE = 2

    # Takes an exclusive flock on f without waiting for a holder: true once
    # taken, false when some process holds it exclusively. A liveness check
    # (#held?, Daemon.lock_held?) holds a shared lock for a moment, and is
    # waited out rather than taken for a holder, for up to PROBE_PATIENCE
    # seconds of back-to-back checks.
    def self.take_lock(f)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + PROBE_PATIENCE
      loop do
        return true if f.flock(File::LOCK_EX | File::LOCK_NB)
        # Only shared locks are there when a shared one can be had: checks.
        return false unless f.flock(File::LOCK_SH | File::LOCK_NB)

        f.flock(File::LOCK_UN)
        return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.005
      end
    end

    # The lock file's third field: its runner can be detached (cycle detach
    # Q1: wf detach signals no other runner).
    DETACH_FIELD = "detach"

    # The lock file reads `<pid> <run>`, with DETACH_FIELD after it when the
    # runner can be detached.
    def hold(run, wait:, detach: false)
      File.open(run_lock_path(run), File::RDWR | File::CREAT, 0o644) do |f|
        got = wait ? f.flock(File::LOCK_EX) : Store.take_lock(f)
        raise Locked, "wf: run #{run} is already live" unless got

        f.truncate(0)
        f.write("#{Process.pid} #{run}#{" #{DETACH_FIELD}" if detach}\n")
        f.flush
        yield
      end
    end

    # True while some process holds an exclusive lock on path.
    def held?(path)
      return false unless File.exist?(path)

      File.open(path, File::RDONLY) do |f|
        got = f.flock(File::LOCK_SH | File::LOCK_NB)
        f.flock(File::LOCK_UN) if got
        !got
      end
    rescue Errno::ENOENT
      false
    end

    # The run a pre-per-run-lock runner names in <state>/lock while it holds
    # it, or nil.
    def old_lock_run
      return nil unless held?(lock_path)

      File.read(lock_path).split[1]
    rescue Errno::ENOENT
      nil
    end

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
