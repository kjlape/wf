# frozen_string_literal: true

require "json"
require "fileutils"
require "securerandom"
require "time"
require_relative "bundle"
require_relative "project"
require_relative "store"
require_relative "trust"

module Wf
  # The runs `wf run` refused because nobody trusts their workflow yet, kept
  # until somebody does (cycle trust-and-step-hooks 08), in
  # $XDG_STATE_HOME/wf/waiting/: requests.json, and each workflow's bytes
  # under code/<digest>. Only this class writes there. It neither trusts nor
  # starts anything (Waiting::Start does, 09), and evaluates nothing.
  #
  # A request is one project's question whether to trust one workflow:
  #   id "trust-<16 hex>", root (the state root), project, digest, opened_at,
  #   refused_at (when a run was last refused that it was open for already),
  #   sent_at (nil until a hook sent it), sends (when it was sent, or first
  #   tried to be, and again each time its item was deleted), ended (how, nil while it's open:
  #   "trusted" once trusting it has left no run waiting or starting;
  #   "expired"; "gone", its runs' directories; "declined"; "outdated", their
  #   code changed, or "edited", a post of its item, when runs are asked about
  #   anew; "overtaken", their code is now some that's trusted) and ended_at,
  #   declined (through which hook, {hook, author, url, at}), approved (how
  #   a 👍 approved it, {hook, author, url, at}; or {request, at} when that was
  #   on another project's; it's trusted only after that), and runs, each:
  #     id "w-<n>", dir, workflow, request, inputs, branch (or nil), asked_by
  #     ({role, run} as its environment claims, or nil), at, and state:
  #     waiting, starting, started (then run), failed (then why, and
    #     unsure when it may have started all the same), declined,
  #     expired, withdrawn or outdated; and turned_away, when the same run
  #     typed by hand was (Already).
  # All of them are hashes of strings as read from the file, times ISO 8601.
  class Waiting
    class Error < StandardError; end
    # A lock that somebody else holds.
    class Busy < Error; end

    # Trusting the workflow started this run already, or is starting it.
    class Already < Error
      attr_reader :request, :run

      def initialize(request, run)
        @request = request
        @run = run
        super("wf: this run already started when the workflow was trusted")
      end
    end

    MAX = 10 # runs waiting per state root
    SENT = 10 # requests a project may have sent in a day
    DAY = 24 * 60 * 60
    LONGEST = 20_000 # characters of a run's workflow name, request and inputs
    WEEK = 7 * 24 * 60 * 60
    ID = /\Atrust-\h{4,16}\z/
    # What a run was asked with.
    ASKED = %w[dir workflow request inputs branch asked_by at].freeze
    RUN_ID = /\Aw-[1-9][0-9]*\z/
    FULL_ID = %r{\Atrust-\h{4,16}/w-[1-9][0-9]*\z}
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
        requests, whole = parse
        set_aside unless whole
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
    #   :full      MAX runs wait already; not kept
    #   :limit     the project had SENT requests sent within a day, and this
    #              would be one more; not kept
    #   :too_long  its words, or the code, which then couldn't run; not kept
    # Runs that wait in the same directory, for code that was there before, wait
    # under this one's request from now on.
    # Raises, keeping nothing, on text that isn't UTF-8 and on any file trouble.
    def keep(root:, project:, dir:, workflow:, request:, inputs:, bundle:, branch: nil, asked_by: nil)
      run = { "id" => nil, **words(dir: dir, workflow: workflow, request: request, inputs: inputs),
              "branch" => branch && utf8!(branch), "asked_by" => asker(asked_by), "at" => now, "state" => "waiting" }
      return :too_long if [run["workflow"], run["request"], *run["inputs"].flatten].sum(&:length) > LONGEST
      return :too_long if bundle.bytes.bytesize > Store::BLOB_CAP

      of = { "root" => utf8!(root), "project" => utf8!(project), "digest" => bundle.digest }
      change do |requests|
        open = open_for(requests, of, bundle)
        open["refused_at"] = now if open
        mine = requests.select { |r| r >= of }.flat_map { |r| r["runs"] }
        next :waiting if mine.any? { |r| same?(r, run) && self.class.held?(r) }
        next :declined if declined_anywhere?(requests, of, run)

        moving = requests.select { |r| r >= of.except("digest") && r["digest"] != bundle.digest && r["ended"].nil? }
                         .flat_map { |r| waiting(r).select { |x| x["dir"] == run["dir"] }.map { |x| [r, x] } }
        others = requests.select { |r| r["root"] == of["root"] }.flat_map { |r| held(r) }.reject { |x| same?(x, run) }
        next :full if others.size >= MAX
        next :limit if (open.nil? || sends(open).empty?) && sent_out?(requests, of["project"])

        outcome = open ? :added : :asked
        ask(requests, of, bundle, run)
        moving.each { |_, x| move_to(requests, of, bundle, x) }
        moving.map(&:first).uniq.each { |r| r.merge!("ended" => "outdated", "ended_at" => now) if held(r).empty? }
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

    # [request, run] for each run that trusting the code with that digest
    # starts: waiting, in an open request under 7 days old.
    def startable(digest, requests = self.requests)
      requests.select { |r| r["digest"] == digest && r["ended"].nil? && !expired?(r) }.flat_map do |r|
        r["runs"].filter_map { |run| [r, run] if run["state"] == "waiting" }
      end
    end

    # Whether a hook may send the request now, and as an item anew that was
    # deleted on the service (again): nil once its project had SENT sent within
    # a day, however they ended and wherever they came from. :counted when it's
    # one more of those from now on; true when it's one already.
    def sending(request, again: false)
      return true unless again || sends(request).empty?

      change do |requests|
        ours = current(requests, request) or next
        next true unless again || sends(ours).empty?
        next if sent_out?(requests, ours["project"])

        ours["sends"] = [*sends(ours), now]
        ours["sent_at"] = now if again
        :counted
      end
    end

    # One that #sending has just counted has not been sent after all.
    def unsent(request)
      change do |requests|
        ours = current(requests, request) or next
        sends = sends(ours)[...-1]
        sends.empty? ? ours.delete("sends") : ours["sends"] = sends
      end
    end

    # Notes that a hook sent the request, at that time: the first one's counts.
    def sent(request, at)
      change do |requests|
        ours = current(requests, request) or next
        ours["sends"] = [at] if sends(ours).empty?
        ours["sent_at"] ||= at
      end
    end

    # Ends a request that's still as it was seen, open and with the same runs,
    # none of them starting: its runs get the state given. The request, or nil.
    def end!(request, how, runs:)
      change do |requests|
        ours = current(requests, request)
        next unless ours && ours["ended"].nil? && held(ours) == held(request) && held(ours).none? { |r| r["state"] == "starting" }

        held(ours).each { |run| run["state"] = runs }
        ours.merge!("ended" => how, "ended_at" => now)
      end
    end

    # Marks a request approved through a hook (via: {hook, author, url}), and
    # with it the others for the same code, whose runs start too. The request,
    # or nil: no run of it waits any more, or its code isn't kept as it was.
    def approve!(request, via)
      change do |requests|
        ours = current(requests, request)
        next unless ours && startable(ours["digest"], [ours]).any? && bundle(ours["digest"])

        others = startable(ours["digest"], requests).map(&:first).uniq - [ours]
        others.each { |r| r["approved"] ||= { "request" => ours["id"], "at" => now } }
        ours.merge!("approved" => { **via, "at" => now })
      end
    end

    # Asks anew about runs that wait on a request, under another each for the
    # code they're to have: code, run id => Bundle. ends: how the request ends
    # by that, if it does; then the others' runs are "outdated" too, and it's
    # only done if the request is as it was seen, as #end! has it. And only if
    # the block, given the request under the lock, says it may.
    # True; false when nothing was done; or :often, as the project had SENT sent
    # within a day: whatever makes it happen again and again mustn't flood a
    # tracker.
    def resend(request, code, ends: nil)
      change do |requests|
        ours = current(requests, request)
        next false unless ours && ours["ended"].nil? && yield(ours)
        next false if ends && (held(ours) != held(request) || held(ours) != waiting(ours))

        of = ours.slice("root", "project")
        anew = waiting(ours).select { |run| code[run["id"]] && !declined?(requests, of, code[run["id"]], run) }
        next false if anew.empty?
        next :often if ends && sent_out?(requests, of["project"])

        if ends
          waiting(ours).each { |run| run["state"] = "outdated" unless anew.include?(run) }
          ours.merge!("ended" => ends, "ended_at" => now)
        end
        anew.each { |run| move_to(requests, of, code[run["id"]], run) }
        ours.merge!("ended" => "outdated", "ended_at" => now) if ours["ended"].nil? && held(ours).empty?
        true
      end
    end

    # Declines a request through a hook (via: as #approve!'s), and every run
    # that waits on it, if it's open, none of them is being started, and the
    # block, given the request under the lock, says it may. The request, or nil.
    def decline!(request, via)
      change do |requests|
        ours = current(requests, request)
        next unless ours && ours["ended"].nil? && held(ours).none? { |r| r["state"] == "starting" } && yield(ours)

        held(ours).each { |run| run["state"] = "declined" }
        ours.merge!("declined" => { **via, "at" => now }, "ended" => "declined", "ended_at" => now)
      end
    end

    # Calls the block, which is to trust the code, if a request that #approve!
    # marked is open still: what it does, or nil. Under the lock, so that a
    # decline comes before it or not at all.
    def approved(request)
      change do |requests|
        ours = current(requests, request)
        yield if ours && ours["ended"].nil? && ours["approved"]
      end
    end

    # Whether a request's 7 days are over.
    def expired?(request) = week_old?(request["sent_at"] || request["opened_at"])

    # Marks a startable run `starting`: the run, or nil when it no longer is
    # startable. Whoever gets it alone may start it, inside #starting.
    def claim(request, run)
      change do |requests|
        ours, found = startable(request["digest"], requests).find { |r, x| r["id"] == request["id"] && x["id"] == run["id"] }
        found && set(ours, found, "state" => "starting")
      end
    end

    # Gives a run new fields (state:, run:, why:, unsure:) if its state is from still:
    # the run, or nil.
    def move(request, run, from:, **fields)
      change do |requests|
        ours = current(requests, request) or next
        found = ours["runs"].find { |x| x["id"] == run["id"] && x["state"] == from }
        found && set(ours, found, fields.transform_keys(&:to_s))
      end
    end

    # Around claiming runs and recording what became of them: for as long as
    # somebody is in here, #abandon knows that a run may yet be started.
    # Slow work is fine in here; the store's own lock isn't held.
    def starting
      prepare!
      flock("starting", File::LOCK_SH) { yield }
    end

    # Gives each run left `starting` by a process that died the fields the
    # block has for it, given its request and it: [request, run] each. None
    # while somebody is starting some.
    def abandon
      stuck = ->(r) { r["runs"].select { |run| run["state"] == "starting" } }
      return [] if requests.none? { |r| stuck.(r).any? }

      prepare!
      flock("starting", File::LOCK_EX, patience: 0) do
        left = requests.flat_map { |r| stuck.(r).map { |run| [r, run, yield(r, run)] } }
        left.filter_map do |r, run, fields|
          moved = move(r, run, from: "starting", **fields)
          [r, moved] if moved
        end
      end
    rescue Busy
      []
    end

    # The next three are for a run that somebody typed by hand: dir, workflow,
    # request and inputs, and the digest of the code it's at. They raise
    # Already, once for each run trusting the workflow started, when that is
    # the same run and is being started or is live.
    def turn_away(**run) = typed(run, turn_away: true)

    # Takes it off the list: it runs now, so it isn't to start by itself as
    # well.
    def withdraw(turn_away: false, **run) = typed(run, turn_away: turn_away, to: "withdrawn")

    # Marks it `starting`, for as long as it's on its way: a Taken, whose
    # #settle says what became of it; nil when it isn't on the list. Nothing
    # else starts it meanwhile.
    def take(turn_away: false, **run)
      return unless typed?(run)

      prepare!
      lock = open_lock("starting", File::LOCK_SH)
      Taken.new(self, lock, typed(run, turn_away: turn_away, to: "starting"))
    rescue StandardError
      lock&.close
      raise
    end

    # What #take took.
    class Taken
      def initialize(waiting, lock, taken)
        @waiting = waiting
        @lock = lock
        @taken = taken
      end

      # It's "withdrawn" once it has started, or back to "waiting"; only the
      # first call counts.
      def settle(state)
        return if @lock.closed?

        @taken.each { |r, found| @waiting.send(:settle, r, found, state) }
      ensure
        @lock.close unless @lock.closed?
      end
    end

    # Around asking the daemon to start it; returns what the block does. It's
    # off the list unless the block returns false or nil: it wasn't started.
    # Nothing else starts it meanwhile.
    def hand_over(**run)
      return yield unless typed?(run)

      starting do
        taken = typed(run, turn_away: true, to: "starting")
        state = "withdrawn" # whatever goes wrong, it may have started
        begin
          started = yield
          state = "waiting" unless started
          started
        rescue Daemon::Client::NotRunning
          state = "waiting"
          raise
        ensure
          taken.each { |r, found| settle(r, found, state) }
        end
      end
    end

    # The files of runs that waited which wf can't read: requests.json as it
    # is, or as it was set aside, until the owner deletes them.
    def damaged
      return [] unless own?

      aside = Dir.children(@dir).grep(/\Arequests\.json\.damaged-/).sort.map { |name| File.join(@dir, name) }
      (parse.last ? [] : [path]) + aside
    end

    # What a run started for a waiting one has in its run.started (waiting).
    # There never is another of the same.
    def self.id(request, run) = "#{request["id"]}/#{run["id"]}"

    # Whether trusting a run's workflow starts it, or is starting it.
    def self.held?(run) = HELD.include?(run["state"])

    private

    def path = File.join(@dir, "requests.json")
    def code_dir = File.join(@dir, "code")
    def code(digest) = File.join(code_dir, digest)
    def now = @clock.now.utc.iso8601
    def current(requests, request) = requests.find { |r| r.values_at("id", "digest") == request.values_at("id", "digest") }
    def held(request) = request["runs"].select { |r| self.class.held?(r) }
    def waiting(request) = request["runs"].select { |r| r["state"] == "waiting" }

    # The open request of that root and project for the code, with runs held.
    def open_for(requests, of, bundle)
      requests.find { |r| r >= { **of, "digest" => bundle.digest } && r["ended"].nil? && held(r).any? }
    end

    # Puts a run on the open request, or a new one. One that was moved off it
    # is back, with the id that hooks have posted it under.
    def ask(requests, of, bundle, run)
      keep_code(bundle)
      request = open_for(requests, of, bundle) || new_request({ **of, "digest" => bundle.digest }).tap { |r| requests << r }
      back = request["runs"].find { |r| r["state"] == "outdated" && same?(r, run) }
      return back["state"] = "waiting" if back

      request["runs"] << run.merge("id" => "w-#{request["runs"].map { |r| r["id"].delete_prefix("w-").to_i }.max.to_i + 1}")
    end

    # Moves a waiting run to the request for other code, unless it waits there
    # already, or was declined.
    def move_to(requests, of, bundle, run)
      there = open_for(requests, of, bundle)
      there["refused_at"] = now if there
      unless there && held(there).any? { |r| same?(r, run) } || declined?(requests, of, bundle, run)
        ask(requests, of, bundle, run.slice(*ASKED, "state"))
      end
      run["state"] = "outdated"
    end

    def declined?(requests, of, bundle, run)
      requests.any? do |r|
        r >= { **of, "digest" => bundle.digest } && r["runs"].any? { |x| x["state"] == "declined" && same?(x, run) }
      end
    end

    # Whether a 👎 on the project's code has declined a run in any of its
    # worktrees or clones that's this one but for its directory: what's shown of
    # the two is the same.
    def declined_anywhere?(requests, of, run)
      requests.any? do |r|
        r >= of.slice("project", "digest") && r["runs"].any? { |x| x["state"] == "declined" && alike?(x, run) }
      end
    end

    # Whether a project had as many requests sent within a day as it may:
    # whatever state root, worktree or clone they came from. A request is kept
    # for longer than that after it was sent.
    def sent_out?(requests, project)
      mine = requests.select { |r| r["project"] == project }
      mine.flat_map { |r| sends(r) }.count { |at| @clock.now - Time.iso8601(at) < DAY } >= SENT
    end

    def sends(request) = request["sends"] || [request["sent_at"]].compact

    # What makes a run the same run.
    def words(dir:, workflow:, request:, inputs:)
      { "dir" => utf8!(dir), "workflow" => utf8!(workflow), "request" => utf8!(request),
        "inputs" => inputs.to_h { |k, v| [utf8!(k), utf8!(v)] } }
    end

    def same?(a, b) = a["dir"] == b["dir"] && alike?(a, b)
    def alike?(a, b) = %w[workflow request inputs].all? { |k| a[k] == b[k] }

    # [request, run] for each kept run that's the typed one.
    def same_as(typed, requests)
      run = words(**typed.except(:digest))
      requests.select { |r| r["digest"] == typed[:digest] }
              .flat_map { |r| r["runs"].filter_map { |x| [r, x] if same?(x, run) } }
    rescue Error
      [] # one that isn't UTF-8 was never kept
    end

    def typed?(run) = same_as(run, requests).any?

    # Raises Already; else gives the typed run, if it's waiting, the state to:
    # [request, run] each. Both under one lock, so a run can't start by itself
    # in between. Nothing is written for a run that was never kept.
    def typed(run, turn_away:, to: nil)
      find = lambda do |requests|
        same = same_as(run, requests)
        already = same.find { |r, x| already?(r, x) } if turn_away
        [already, to ? startable(run[:digest], requests) & same : []]
      end
      return [] unless find.(requests).any? { |found| found&.any? }

      already, mine = change do |requests|
        find.(requests).tap do |already, mine|
          already ? already.last["turned_away"] = now : mine.each { |r, x| set(r, x, "state" => to) }
        end
      end
      raise Already.new(*already) if already

      mine
    end

    def already?(request, run)
      return false if run["turned_away"]

      case run["state"]
      when "starting" then true
      when "started" then Store.new(request["root"], clock: @clock).live?(run["run"])
      end
    end

    # What became of a run marked `starting`. If it can't be written down, it
    # stays that, and is never started again.
    def settle(request, run, state)
      move(request, run, from: "starting", state: state)
    rescue Error, SystemCallError
      nil
    end

    # A run's new fields; its request ends with its last held run.
    def set(request, run, fields)
      run.merge!(fields)
      request.merge!("ended" => "trusted", "ended_at" => now) if request["ended"].nil? && held(request).empty?
      run
    end

    # Its id is one there never was: a hook's state, and a service, know items
    # by it long after the request is gone.
    def new_request(of)
      id = "trust-#{SecureRandom.hex(8)}"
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

    def locked(&) = flock("lock", File::LOCK_EX, &)

    def flock(name, how, patience: @patience)
      lock = open_lock(name, how, patience: patience)
      yield
    ensure
      lock&.close
    end

    # The lock file, once it's locked that way.
    def open_lock(name, how, patience: @patience)
      lock = File.open(File.join(@dir, name), File::RDWR | File::CREAT, 0o600)
      deadline = monotonic + patience
      until lock.flock(how | File::LOCK_NB)
        raise Busy, "wf: #{lock.path} is held by another process" if monotonic > deadline

        Kernel.sleep 0.02
      end
      lock
    rescue StandardError
      lock&.close
      raise
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    # The requests in the file that are whole; none in a file that isn't.
    def read = parse.first

    # [the requests that are whole, whether all of the file is]. There being
    # none is whole.
    def parse
      text = File.read(path, encoding: Encoding::UTF_8)
      data = JSON.parse(text) if text.valid_encoding?
      list = data["requests"] if data.is_a?(Hash)
      return [[], false] unless list.is_a?(Array)

      whole = list.select { |r| request?(r) }
      [whole, whole.size == list.size]
    rescue Errno::ENOENT
      [[], true]
    rescue SystemCallError, JSON::ParserError, EncodingError
      [[], false]
    end

    # Keeps a copy of a damaged file where #damaged finds it, as it's to be
    # written anew: the runs it kept are known only there.
    def set_aside
      stamp = @clock.now.utc.strftime("%Y%m%dT%H%M%SZ")
      aside = (0..).lazy.map { |n| "#{path}.damaged-#{stamp}#{"-#{n}" if n.positive?}" }.find { |p| !File.exist?(p) }
      FileUtils.cp(path, aside)
      File.chmod(0o600, aside)
    rescue SystemCallError
      nil
    end

    def request?(r)
      r.is_a?(Hash) && text?(r, "id", "root", "project", "digest", "opened_at") &&
        text_or_nil?(r, "refused_at", "sent_at", "ended", "ended_at") &&
        (r["sends"].nil? || times?(r["sends"])) &&
        r.values_at("approved", "declined").compact.all? { |how| how.is_a?(Hash) && text_or_nil?(how, "hook", "author", "url", "request") } &&
        r["id"].match?(ID) && r["digest"].match?(Trust::DIGEST) && r["runs"].is_a?(Array) && r["runs"].all? { |x| run?(x) }
    end

    def run?(r)
      r.is_a?(Hash) && text?(r, "id", "dir", "workflow", "request", "at", "state") &&
        text_or_nil?(r, "branch", "run", "why") && [nil, true].include?(r["unsure"]) &&
        r["id"].match?(RUN_ID) && r["inputs"].is_a?(Hash) && text?(r["inputs"], *r["inputs"].keys) &&
        (r["asked_by"].nil? || (r["asked_by"].is_a?(Hash) && text?(r["asked_by"], "role", "run")))
    end

    def times?(list)
      list.is_a?(Array) && list.all? { |at| at.is_a?(String) && Time.iso8601(at) }
    rescue ArgumentError
      false
    end

    def text?(hash, *keys) = hash.values_at(*keys).all? { |v| v.is_a?(String) && v.valid_encoding? }
    def text_or_nil?(hash, *keys) = text?(hash, *keys.reject { |k| hash[k].nil? })

    # One with a run being started is left for whoever is starting it.
    def sweep(requests)
      requests.each do |r|
        next if r["ended"] || !expired?(r) || held(r).empty?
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

    # Removes the code that no open request is about.
    def tidy(requests)
      names = Dir.children(code_dir).grep(/\A\h{64}(\.tmp)?\z/) - requests.reject { |r| r["ended"] }.map { |r| r["digest"] }
      names.each { |name| FileUtils.rm_f(code(name)) }
    end

    # The lock is held, so a .tmp there is a dead process's. On the disk
    # before it's returned: a run marked `starting` mustn't come back as
    # `waiting` after the power fails.
    def write(path, bytes)
      tmp = "#{path}.tmp"
      FileUtils.rm_f(tmp)
      File.open(tmp, File::WRONLY | File::CREAT | File::EXCL | File::BINARY, 0o600) do |f|
        f.write(bytes)
        f.fsync
      end
      File.rename(tmp, path)
      File.open(File.dirname(path), &:fsync)
    end
  end
end

require_relative "waiting/start"
