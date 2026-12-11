# frozen_string_literal: true

require "time"
require_relative "../../project"
require_relative "../../trust"
require_relative "../../visible"
require_relative "../../waiting"
require_relative "../../waiting/page"
require_relative "../outcome"
require_relative "../reactions"

module Wf
  module Hooks
    module Kinds
      # A request to trust a workflow, for the runs `wf run` refused (Waiting).
      # Its key is <request id>@<project>. A 👍 from the hook's whitelist on its
      # "React here" trusts the code it's about, and starts every run waiting
      # for that. A 👎 there declines those of them that wait on the request.
      #
      # Besides every item's fields, its item has: digest, the code it's about;
      # runs, the ids of those it shows; posts, what the adapter said of wf's
      # posts on it, every one of which must still say so as it's approved;
      # unchecked, when the adapter said nothing of some post, and too_long, when
      # the code isn't shown: nothing on either can ever be an approval.
      class Trust < Kind
        NAME = "trust"
        POSTS = %w[item react].freeze # the posts every item has

        # What the item says as it's closed.
        TRUSTED = "Trusted in wf"
        APPROVED = "Approved via %<hook>s (%<author>s)"
        APPROVED_VIA_OTHER = "Approved via %<hook>s" # another hook than the item's
        APPROVED_ELSEWHERE = "Approved on another project's request"
        STARTED = "%<how>s. Started run %<run>s."
        NOT_STARTED = "%<how>s, but the run didn't start: %<why>s"
        UNSURE = "%<how>s. The run may have started: %<why>s"
        SEVERAL = "%<how>s. Started %<n>d of %<all>d runs."
        DECLINED = "Declined via %<hook>s (%<author>s). Nothing was trusted or started."
        DECLINED_VIA_OTHER = "Declined via %<hook>s. Nothing was trusted or started."
        EXPIRED = "Expired after 7 days. Nothing was trusted or started."
        OUT_OF_DATE = "Out of date: the workflow changed after this was sent. Nothing was trusted or started. A new request follows."
        OVERTAKEN = "Out of date: the workflow changed after this was sent, to a version you already trust. " \
                    "Nothing was started; run it again in wf."
        EDITED = "Edited: a post here was changed or deleted after wf sent it. Nothing was trusted or started. A new request follows."
        GONE = "Closed: the project isn't where it was any more. Nothing was trusted or started."

        # What became of one run, of several; and why one that expired while
        # its code was trusted didn't start.
        LINE_STARTED = %(- %<run>s: %<workflow>s, "%<request>s")
        LINE_NOT_STARTED = %(- not started: %<workflow>s, "%<request>s": %<why>s)
        LINE_UNSURE = %(- may have started: %<workflow>s, "%<request>s": %<why>s)
        LINE_ASKED_ANEW = %(- waiting on a new request: %<workflow>s, "%<request>s": %<why>s)
        RUN_EXPIRED = "it expired after 7 days"

        # What's posted of why a run didn't start: wf's own words, never a path
        # on the machine or what a child wrote last. The output on the machine
        # has the rest.
        WORD = "[A-Za-z0-9_-]{1,64}"
        POSTED = [
          [/\A#{Waiting::Start::STOPPED}\z/o, ->(_) { Waiting::Start::STOPPED }],
          [/ is gone\z/, ->(_) { "its directory is gone" }],
          [/\Ano workflow for /, ->(_) { "no workflow for its project" }],
          [/\A(no workflow :#{WORD})(?: in workflow\.rb\b|\z)/o, ->(m) { m[1] }],
          [/\A(workflow :#{WORD} needs)((?: --input #{WORD}=<value>)+)\z/o, ->(m) { "#{m[1]}#{m[2].gsub("=<value>", "")}" }],
          [/ changed before this run started\z| is not trusted \(sha256 /, ->(_) { Waiting::Start::CHANGED }],
          [/\Arun r-\h+ did not start within \d+ s and was stopped/, ->(_) { "it did not start in time" }],
          [/\Athe daemon (did not answer|closed the connection)/, ->(_) { "the daemon did not answer" }]
        ].freeze
        UNSAID = "its reason stays on the machine, in wf's output"

        def self.posted(why)
          POSTED.each do |form, said|
            m = form.match(why) and return said.(m)
          end
          UNSAID
        end

        # Why a held answer is dropped.
        WHY_VIA = "the workflow was approved via %<hook>s"
        WHY_DECLINED = "the request was declined via %<hook>s"
        WHY_ELSEWHERE = "the workflow was approved on another project's request"
        WHY_TRUSTED = "the workflow was trusted in wf"
        WHY_CHANGED = "the workflow changed"
        WHY_EDITED = "a post was changed or deleted"
        WHY_EXPIRED = "the request expired"
        WHY_GONE = "the project isn't where it was any more"
        WHY_DELETED = "its item was deleted"

        # Why a request isn't sent; and why a 👍 that would have its runs asked
        # about anew doesn't.
        LIMIT = "#{Waiting::SENT} trust requests were sent for this project in the last day"

        # The note kept with the trust.
        NOTE = "trusted %<at>s via %<hook>s (%<author>s) %<url>s"

        # What a service might take for markup in a closing comment: formatting,
        # HTML, mentions, references, links.
        MARKUP = %r{[`*~\[\]<>@\\|&$]|#(?=\w)|(?<!\w)_|_(?!\w)|:(?=//)|(?<=\bwww)\.}i

        def initialize(...)
          super
          @counted = [] # the keys of those that this pass has made one more of the day's
          @unshown = {} # key => the ids of the runs its item doesn't show, as this pass found it
        end

        def name = NAME
        def sends = "trust"
        def protocol = 2

        # One for each open request, as it is when its turn comes: the pass may
        # be a while sending those before it.
        def outgoing
          @state.drafts.select! { |key, _| asking(find(key)).any? }
          waiting.requests.map { |r| "#{r["id"]}@#{r["project"]}" }.lazy.filter_map do |key|
            request = find(key)
            runs = asking(request)
            next if runs.empty? || out?(key, request)

            draft = draft(key, request, runs) or next
            next unless may_send?(key, request)

            Outgoing.new(root: request["root"], key: key, body: { item: draft["item"] })
          end
        end

        def sent?(outgoing, items) = items.key?(outgoing.key)

        # Too long to show whole: to be trusted in wf.
        def instead(outgoing, result)
          short = @state.drafts[outgoing.key]["short"]
          outgoing.with(body: { item: short }) if result["too_long"] && outgoing.body[:item] != short
        end

        def refused(outgoing)
          request = find(outgoing.key) if @counted.delete(outgoing.key)
          waiting.unsent(request) if request
        end

        def forwarded(outgoing, item, result)
          draft = @state.drafts.delete(outgoing.key)
          item.merge!(draft.slice("digest", "runs"))
          item["too_long"] = true if outgoing.body[:item] == draft["short"]
          keep_posts(item, result, "item", "react")
        end

        # Carries on with what a 👍 approved, should the pass that read it have
        # been cut short. Adds the runs refused since, while the hook sends trust requests:
        # whether it posts them is the owner's to say.
        def update(key, item)
          request = find(key, item) or return []
          waiting.sent(request, item["forwarded_at"]) unless request["sent_at"]
          start(request) if request["approved"] && request["ended"].nil? && trusted?(request)
          return [] unless sent_by_hook?

          unshown = asking(request).reject { |run| item["runs"].include?(run["id"]) }
          @unshown[key] = unshown.map { |run| run["id"] }
          unshown.map do |run|
            added = { id: run["id"], body: Waiting::Page.added(run, too_long: item["too_long"]) }
            ["add", { item: { key: key, ref: item["ref"] }, add: added }, ->(result) { added(key, item, run, result) }]
          end
        end

        def poll_fields(_key, item) = item["too_long"] ? {} : { react: true }

        # Nil where nothing said on it counts: its code isn't shown, or the
        # hook no longer sends trust requests.
        def open(key, item)
          return if item["too_long"] || !sent_by_hook?

          request = find(key, item) or return
          Target.new(open: request["ended"].nil? && !trusted?(request), options: 0)
        end

        def decide(signals, _target, held:) = Reactions.decide(signals, whitelist: @hook.whitelist, held: held)

        # A 👎 declines the request. A 👍 trusts the code the item shows, and
        # starts the runs, only if: a daemon is there to start them, and the
        # item shows every run this pass would have had it show (else it's
        # held); all of wf's posts still read as sent, and a run that waits is
        # still at that code (else the runs are asked about anew); and wf still
        # has that code.
        def record(key, item, said, reading)
          return format(Outcome::DROPPED, why: WHY_DELETED) if item["gone_at"]

          request = find(key, item) or return undecided(item)
          return decline(request, said["via"]) || undecided(item) if said["pick"] == Reactions::DECLINE
          return :hold unless daemon?

          as_sent = as_sent?(item, request, reading.posts)
          return if as_sent.nil?
          return resend(item, request, "edited") unless as_sent

          now = code(request)
          return resend(item, request, "outdated", now) unless now.values.any? { |code| code&.digest == request["digest"] }

          return :hold if unshown?(key, request)

          approve(request, said["via"]) || undecided(item)
        end

        # Nil while a run is being started, or waits for the daemon to.
        def ended(key, item)
          # One never sent whole has no digest, nor anything said on it.
          request = find(key, (item unless item["unfinished"])) or return lost(item)
          request = settled(key, request)
          case request["ended"]
          when "trusted" then closing_trusted(request)
          when "expired" then trusted?(request) ? closing_trusted(request) : closing("expired", EXPIRED, WHY_EXPIRED)
          when "declined" then closing_declined(request)
          when "outdated" then trusted?(request) ? closing_trusted(request) : closing("out_of_date", OUT_OF_DATE, WHY_CHANGED)
          when "overtaken" then closing("out_of_date", OVERTAKEN, WHY_CHANGED)
          when "edited" then closing("edited", EDITED, WHY_EDITED)
          when "gone" then closing("gone", GONE, WHY_GONE)
          end
        end

        private

        def waiting = @waiting ||= Waiting.new(@env, clock: @clock)
        def trust = @trust ||= Wf::Trust.from_env(@env)
        def trusted?(about) = trust.trusted?(about["digest"].to_s)

        # The request a key is about, as it is now; its item's, about the code
        # the item is about.
        def find(key, item = nil)
          id = key.split("@", 2).first
          waiting.requests.find { |r| r["id"] == id && (item.nil? || r["digest"] == item["digest"]) }
        end

        # The runs an owner's trust is wanted for. None once there's nothing to
        # ask: the code is trusted, or no run could start.
        def asking(request)
          return [] if request.nil? || trusted?(request)

          runs = waiting.startable(request["digest"], [request]).map(&:last)
          runs.any? { |run| File.directory?(run["dir"]) } ? runs : []
        end

        # Whether its item has been sent, whole. One deleted on the service is sent
        # anew once a run is refused again, and has 7 days again.
        def out?(key, request)
          item = @state.out[key] or return false
          !again?(item, request)
        end

        def again?(item, request) = item["gone_at"] && request["refused_at"].to_s >= item["gone_at"]

        # Whether it's one of as many as a project may have sent in a day.
        def may_send?(key, request)
          again = (item = @state.out[key]) && again?(item, request)
          counted = waiting.sending(request, again: again)
          unless counted
            @refuse.(key, LIMIT)
            return false
          end

          @counted << key if counted == :counted
          @state.items.delete(key) if again
          true
        end

        # What's sent as the item, the same until it's out: a try that failed
        # may have posted some of it, or all, and the next only adds what's
        # missing. Its short form is for an item that's too long. Nil when the
        # request's code can't be read.
        def draft(key, request, runs)
          @state.drafts[key] ||= begin
            bundle = waiting.bundle(request["digest"]) or return
            page = Waiting::Page.new(request, runs, bundle, changes(request, bundle))
            item, short = [page.item, page.too_long].map do |shown|
              { kind: NAME, key: key, project: request["project"], choices: [], **shown }
            end
            JSON.parse(JSON.generate(digest: request["digest"], runs: runs.map { |run| run["id"] }, item: item, short: short))
          end.tap { @state.save }
        end

        # A state root may have several projects' runs (WF_STATE_DIR): only
        # the request's own project's code is shown as what it changed from.
        def changes(request, bundle)
          store = store_of(request)
          Waiting::Changes.find(bundle, store: store, trust: trust, ours: ->(run) { project_of(store, run) == request["project"] })
        end

        # The name of the project a run is of; nil when it can't be told.
        def project_of(store, run)
          dir = store.events(run).find { |e| e["type"] == "run.started" }&.dig("payload", "dir")
          Project.resolve(cwd: dir, env: @env).name if dir && File.directory?(dir)
        end

        def added(key, item, run, result)
          raise Refused, Hooks::Pass::TOO_LONG if result["too_long"]

          @unshown[key].delete(run["id"])
          item["runs"] << run["id"]
          keep_posts(item, result, "added #{run["id"]}")
        end

        # What the result says of the posts just sent: first and its parts, as
        # many as it says it took, and the others named. One without them all
        # can never be approved.
        def keep_posts(item, result, first, *others)
          posts = result["posts"]
          item["posts"] = { **item["posts"].to_h, **posts } if posts.is_a?(Hash) && posts.any?
          parts = result["parts"]
          named = (2..parts).map { |n| first == "item" ? "part #{n}" : "#{first} part #{n}" } if parts.is_a?(Integer) && parts.between?(1, 10)
          item["unchecked"] = true unless named && [first, *named, *others].all? { |post| item["posts"].to_h.key?(post) }
        end

        # A reaction that changes nothing now. What's held isn't held on.
        def undecided(item)
          item.delete("pending")
          nil
        end

        # Whether there's a daemon to start runs, and it isn't stopping.
        def daemon? = Daemon::Client.running?(@env) && Daemon::StopFlag.new(@env).request.nil?

        # Whether a run that waits isn't on the item, though this pass has tried
        # to add it: a 👍 would start what nobody could have read. One refused
        # since is not of those.
        def unshown?(key, request)
          request["runs"].any? { |run| run["state"] == "waiting" && @unshown[key]&.include?(run["id"]) }
        end

        # Whether each of wf's posts on the item says now what it said as it
        # was sent: true, false, or nil when that can't be told, as of a post
        # wf has no record of.
        def as_sent?(item, request, now)
          sent = item["posts"]
          return if item["unchecked"] || !sent.is_a?(Hash) || !now.is_a?(Hash)
          return unless POSTS.all? { |post| sent.key?(post) } && sent.values.all?(String)

          return false unless sent.all? { |post, says| now[post] == says }

          true if (now.keys - sent.keys).none? { |post| unknown?(post, request) }
        end

        # Whether a post that's no known one's may say something of what a 👍
        # starts. That of a run that no longer waits, its add's result lost,
        # doesn't.
        def unknown?(post, request)
          run = post[/\Aadded (w-\d+)(?: part \d+)?\z/, 1] or return post.start_with?("added ", "part ")

          request["runs"].none? { |r| r["id"] == run && !Waiting.held?(r) }
        end

        # The code the directory of each run held has now: its id => a Bundle,
        # or nil when that can't be read.
        def code(request)
          request["runs"].select { |run| Waiting.held?(run) }.to_h { |run| [run["id"], starter.code(request, run)] }
        end

        # Ends the request: as ends, its runs asked about anew at the code they
        # have now; or, once the owner trusts all of that, with nothing more to
        # ask. It stays as it is when there's no telling, or that was done too
        # often. What's returned is #record's.
        def resend(item, request, ends, now = code(request))
          anew = now.compact.reject { |_, code| trust.trusted?(code.digest) }
          if anew.any?
            done = waiting.resend(request, anew, ends: ends) { |r| !trusted?(r) }
            return LIMIT if done == :often
          elsif now.any? && now.values.all?
            overtake(request)
          end
          undecided(item)
        end

        def overtake(request) = waiting.end!(request, "overtaken", runs: "outdated")

        # Whether every run that waits is at code the owner trusted since the
        # request was opened. Code trusted before that may only be another
        # branch, checked out for a while.
        def overtaken?(request)
          newly = trust.since(Time.iso8601(request["opened_at"]))
          newly.any? && code(request).values.then { |all| all.any? && all.all? { |code| code && newly.include?(code.digest) } }
        end

        # Nothing once the code is trusted: its runs start, if they haven't yet.
        def decline(request, via) = waiting.decline!(request, via) { |r| !trusted?(r) } && :recorded

        # What was sent is trusted, never what's there now: the digest the
        # request has, of the code wf kept as it was sent. Runs at other code
        # by now are asked about anew. The request says it's approved before
        # its code is trusted, so a pass cut short in between can be carried on
        # (#update), and at most leaves it said and not so. Nil if somebody
        # ended the request in between (a 👎 through another hook).
        def approve(request, via)
          request = waiting.approve!(request, via) or return
          split(request["digest"])
          note = format(NOTE, at: @clock.now.iso8601, hook: via["hook"], author: via["author"], url: via["url"]).strip
          waiting.approved(request) { trusted?(request) || trust.trust!(request["digest"], note: note) } or return
          start(request)
          :recorded
        end

        # Moves the runs that wait for the code, in every project, but whose
        # directory has other code now that the owner doesn't trust.
        def split(digest)
          waiting.startable(digest).map(&:first).uniq.each do |request|
            newer = code(request).compact.reject { |_, code| code.digest == digest || trust.trusted?(code.digest) }
            waiting.resend(request, newer) { true } if newer.any?
          end
        end

        # Every run waiting for the code, in every project, with the daemon's
        # own environment.
        # Why one didn't start is told in full on the machine alone.
        def start(request)
          starter.call(request["digest"]).each { |o| @tell.(o.to_s.delete_prefix("wf: ")) if o.mine && o.state == :failed }
        end
        def starter = @starter ||= Waiting::Start.new(@env, clock: @clock)

        # The request, ended if its time is up or its runs have nowhere to run.
        def settled(key, request)
          return request if request["ended"]

          if waiting.expired?(request)
            waiting.change { nil } # expires it
          elsif !trusted?(request) && request["runs"].none? { |run| Waiting.held?(run) && File.directory?(run["dir"]) }
            waiting.end!(request, "gone", runs: "withdrawn")
          elsif !trusted?(request) && overtaken?(request)
            overtake(request)
          end
          find(key) || request
        end

        # The end of an item whose request wf has no more: it ended over 7 days
        # ago, or somebody removed it.
        def lost(item)
          return closing("trusted", "#{TRUSTED}.", WHY_TRUSTED) if trusted?(item)

          closing("expired", EXPIRED, WHY_EXPIRED) if @clock.now - Time.iso8601(item["forwarded_at"]) > Waiting::WEEK
        end

        # why: the note's, for an answer held on the item. via: whose approval
        # it was.
        def closing(kind, text, why, via = nil)
          Outcome::Ended.new(kind: kind, text: text, dropped: format(Outcome::DROPPED, why: why), via: via)
        end

        # As the request's code was trusted: by a 👍 on it or on another
        # project's request, or in wf.
        def closing_trusted(request)
          via = request["approved"]
          return closing("trusted", started(TRUSTED, request), WHY_TRUSTED) unless via
          return closing("trusted", started(APPROVED_ELSEWHERE, request), WHY_ELSEWHERE) unless via["hook"]

          via = via.transform_keys(&:to_sym)
          how = format(via[:hook] == @hook.name ? APPROVED : APPROVED_VIA_OTHER, via)
          closing("trusted", started(how, request), format(WHY_VIA, via), via)
        end

        def closing_declined(request)
          via = request["declined"].transform_keys(&:to_sym)
          closing("declined", format(via[:hook] == @hook.name ? DECLINED : DECLINED_VIA_OTHER, via), format(WHY_DECLINED, via), via)
        end

        # What trusting the workflow started. A run typed by hand meanwhile
        # isn't of those.
        def started(how, request)
          runs = request["runs"].reject { |run| run["state"] == "withdrawn" }
          return "#{how}." if runs.empty?
          return one_started(how, runs.first) if runs.one?

          count = format(SEVERAL, how: how, n: runs.count { |run| run["state"] == "started" }, all: runs.size)
          [count, "", *runs.map { |run| line(request, run) }].join("\n")
        end

        def one_started(how, run)
          return format(STARTED, how: how, run: run["run"]) if run["state"] == "started"

          format(run["unsure"] ? UNSURE : NOT_STARTED, how: how, why: why(run))
        end

        def line(request, run)
          form = if run["state"] == "started" then LINE_STARTED
                 elsif run["unsure"] then LINE_UNSURE
                 elsif asked_anew?(request, run) then LINE_ASKED_ANEW
                 else LINE_NOT_STARTED
                 end
          format(form, run: run["run"], workflow: plain(run["workflow"]), request: plain(run["request"]), why: why(run))
        end

        def why(run)
          case run["state"]
          when "outdated" then Waiting::Start::CHANGED
          when "expired" then RUN_EXPIRED
          else plain(self.class.posted(run["why"].to_s))
          end
        end

        # Whether a run whose workflow changed waits for that to be trusted.
        def asked_anew?(request, run)
          run["state"] == "outdated" && waiting.requests.any? do |r|
            r["ended"].nil? && r.values_at("root", "project") == request.values_at("root", "project") &&
              r["runs"].any? { |x| x["state"] == "waiting" && %w[dir workflow request inputs].all? { |k| x[k] == run[k] } }
          end
        end

        # A run's words, or wf's about it, as a closing comment shows them.
        def plain(text) = Visible.brief(text, naming: MARKUP)
      end
    end
  end
end
