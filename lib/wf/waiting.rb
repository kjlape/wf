# frozen_string_literal: true

require "json"
require "fileutils"
require "securerandom"
require "time"
require_relative "bundle"
require_relative "project"
require_relative "trust"

module Wf
  # The runs `wf run` refused because nobody trusts their workflow yet, kept
  # until somebody does (cycle trust-and-step-hooks 08), in
  # $XDG_STATE_HOME/wf/waiting/: requests.json, and each workflow's bytes
  # under code/<digest>. Only this class writes there. It neither trusts nor
  # starts anything, and evaluates nothing.
  #
  # A request is one project's question whether to trust one workflow:
  #   id "trust-<4 hex>", root (the state root), project, digest, opened_at,
  #   sent_at (nil until a hook sent it), ended (how, nil while it's open) and
  #   ended_at, and runs, each:
  #     id "w-<n>", dir, workflow, request, inputs, branch (or nil), asked_by
  #     ({role, run} as its environment claims, or nil), at, and state:
  #     waiting, starting, started (then run), failed (then why), declined,
  #     expired, withdrawn or outdated.
  # All of them are hashes of strings as read from the file, times ISO 8601.
  class Waiting
    class Error < StandardError; end

    MAX = 10 # runs waiting per project
    LONGEST = 20_000 # characters of a run's workflow name, request and inputs
    WEEK = 7 * 24 * 60 * 60
    ID = /\Atrust-\h{4}\z/
    RUN_ID = /\Aw-[1-9][0-9]*\z/
    # The states of a run that trusting the workflow starts, or is starting.
    HELD = %w[waiting starting].freeze
    LONGEST_NAME = 200 # characters of an asker's role or run

    def self.dir(env) = File.join(Project.state_home(env), "waiting")

    # patience: how many seconds to wait for the lock.
    def initialize(env, clock:, patience: 5)
      @dir = self.class.dir(env)
      @clock = clock
      @patience = patience
    end

    # Every request as last written, without the lock: for showing, and for
    # deciding what to change, not for changing.
    def requests = (read if own?) || []

    # Yields the requests, to change in place, while holding the lock, and
    # then writes them; returns what the block does. A block that raises
    # writes nothing. Not to be nested, and nothing slow goes in one (P5).
    # What's older than 7 days is swept first: a request open that long
    # expires, and one that ended goes.
    def change
      prepare!
      locked do
        requests = read
        sweep(requests)
        result = yield requests
        write(path, "#{JSON.generate("requests" => requests)}\n")
        tidy(requests)
        result
      end
    end

    # Keeps a refused run, unless it's kept already. One of:
    #   :asked     a new request, for it alone
    #   :added     kept under a request that other runs wait on
    #   :waiting   it waits already
    #   :declined  it was declined less than 7 days ago; not kept
    #   :full      the project has MAX runs waiting; not kept
    #   :too_long  not kept
    # Raises, keeping nothing, on text that isn't UTF-8 and on any file trouble.
    def keep(root:, project:, dir:, workflow:, request:, inputs:, bundle:, branch: nil, asked_by: nil)
      run = { "id" => nil, "dir" => utf8!(dir), "workflow" => utf8!(workflow), "request" => utf8!(request),
              "inputs" => inputs.to_h { |k, v| [utf8!(k), utf8!(v)] }, "branch" => branch && utf8!(branch),
              "asked_by" => asker(asked_by), "at" => now, "state" => "waiting" }
      return :too_long if [run["workflow"], run["request"], *run["inputs"].flatten].sum(&:length) > LONGEST

      of = { "root" => utf8!(root), "project" => utf8!(project), "digest" => bundle.digest }
      change do |requests|
        mine = requests.select { |r| r >= of }
        already = mine.flat_map { |r| r["runs"] }.select { |r| same?(r, run) }.map { |r| r["state"] }
        next :declined if already.include?("declined")
        next :waiting if already.intersect?(HELD)
        next :full if requests.select { |r| r["root"] == of["root"] }.sum { |r| held(r).size } >= MAX

        keep_code(bundle)
        open = mine.find { |r| r["ended"].nil? && held(r).any? }
        outcome = open ? :added : :asked
        requests << open = new_request(of, requests) unless open
        run["id"] = "w-#{open["runs"].map { |r| r["id"].delete_prefix("w-").to_i }.max.to_i + 1}"
        open["runs"] << run
        outcome
      end
    end

    # The kept workflow with that digest, as Bundle.read gave it; nil when
    # there's none, or it's no longer what its name says.
    def bundle(digest)
      return unless digest.match?(Trust::DIGEST) && own? && File.file?(code(digest))

      bytes = File.binread(code(digest))
      return unless Trust.digest(bytes) == digest

      bundle = Bundle.parse(bytes)
      bundle if bundle.digest == digest
    rescue SystemCallError, JSON::ParserError, DSL::Error
      nil
    end

    # Whether trusting a run's workflow starts it, or is starting it.
    def self.held?(run) = HELD.include?(run["state"])

    private

    def path = File.join(@dir, "requests.json")
    def code_dir = File.join(@dir, "code")
    def code(digest) = File.join(code_dir, digest)
    def now = @clock.now.utc.iso8601
    def held(request) = request["runs"].select { |r| self.class.held?(r) }
    def same?(a, b) = %w[dir workflow request inputs].all? { |k| a[k] == b[k] }

    def new_request(of, requests)
      id = "trust-#{SecureRandom.hex(2)}" until id && requests.none? { |r| r["id"] == id }
      { "id" => id, **of, "opened_at" => now, "sent_at" => nil, "ended" => nil, "ended_at" => nil, "runs" => [] }
    end

    # text's bytes as UTF-8: a shell's words are marked otherwise under
    # another locale.
    def utf8!(text)
      text = text.dup.force_encoding(Encoding::UTF_8)
      text.valid_encoding? ? text : raise(Error, "wf: not UTF-8: #{text.inspect}")
    end

    def asker(claim)
      names = claim&.values_at("role", "run") or return
      return unless names.all? { |n| n.is_a?(String) && n.length <= LONGEST_NAME }

      %w[role run].zip(names.map { |n| utf8!(n) }).to_h
    rescue Error
      nil
    end

    # Whether the directory is this user's own, and no link elsewhere.
    def own?
      stat = File.lstat(@dir)
      stat.directory? && stat.owned?
    rescue SystemCallError
      false
    end

    def prepare!
      FileUtils.mkdir_p(@dir, mode: 0o700)
      raise Error, "wf: #{@dir} is not a directory of yours" unless own?

      File.chmod(0o700, @dir)
      FileUtils.mkdir_p(code_dir, mode: 0o700)
    end

    def locked
      File.open(File.join(@dir, "lock"), File::RDWR | File::CREAT, 0o600) do |lock|
        deadline = monotonic + @patience
        until lock.flock(File::LOCK_EX | File::LOCK_NB)
          raise Error, "wf: #{lock.path} is held by another process" if monotonic > deadline

          Kernel.sleep 0.02
        end
        yield
      end
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    # The requests in the file that are whole; none in a file that isn't.
    def read
      text = File.read(path, encoding: Encoding::UTF_8)
      data = JSON.parse(text) if text.valid_encoding?
      list = data["requests"] if data.is_a?(Hash)
      list.is_a?(Array) ? list.select { |r| request?(r) } : []
    rescue SystemCallError, JSON::ParserError, EncodingError
      []
    end

    def request?(r)
      r.is_a?(Hash) && text?(r, "id", "root", "project", "digest", "opened_at") &&
        text_or_nil?(r, "sent_at", "ended", "ended_at") &&
        r["id"].match?(ID) && r["digest"].match?(Trust::DIGEST) && r["runs"].is_a?(Array) && r["runs"].all? { |x| run?(x) }
    end

    def run?(r)
      r.is_a?(Hash) && text?(r, "id", "dir", "workflow", "request", "at", "state") &&
        text_or_nil?(r, "branch", "run", "why") &&
        r["id"].match?(RUN_ID) && r["inputs"].is_a?(Hash) && text?(r["inputs"], *r["inputs"].keys) &&
        (r["asked_by"].nil? || (r["asked_by"].is_a?(Hash) && text?(r["asked_by"], "role", "run")))
    end

    def text?(hash, *keys) = hash.values_at(*keys).all? { |v| v.is_a?(String) && v.valid_encoding? }
    def text_or_nil?(hash, *keys) = text?(hash, *keys.reject { |k| hash[k].nil? })

    # One with a run being started is left for whoever is starting it.
    def sweep(requests)
      requests.each do |r|
        next if r["ended"] || !week_old?(r["sent_at"] || r["opened_at"]) || held(r).empty?
        next if r["runs"].any? { |run| run["state"] == "starting" }

        held(r).each { |run| run["state"] = "expired" }
        r.merge!("ended" => "expired", "ended_at" => now)
      end
      requests.reject! do |r|
        (r["ended"] || held(r).empty?) && week_old?(r["ended_at"] || r["sent_at"] || r["opened_at"])
      end
    end

    # A time that can't be read is long past.
    def week_old?(time)
      @clock.now - Time.iso8601(time) > WEEK
    rescue ArgumentError
      true
    end

    def keep_code(bundle)
      write(code(bundle.digest), bundle.bytes) unless bundle(bundle.digest)
    end

    # Removes the code that no request is about.
    def tidy(requests)
      names = Dir.children(code_dir).grep(/\A\h{64}(\.tmp)?\z/) - requests.map { |r| r["digest"] }
      names.each { |name| FileUtils.rm_f(code(name)) }
    end

    # The lock is held, so a .tmp there is a dead process's.
    def write(path, bytes)
      tmp = "#{path}.tmp"
      FileUtils.rm_f(tmp)
      File.open(tmp, File::WRONLY | File::CREAT | File::EXCL | File::BINARY, 0o600) { |f| f.write(bytes) }
      File.rename(tmp, path)
    end
  end
end
