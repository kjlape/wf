# frozen_string_literal: true

require "time"
require_relative "../../project"
require_relative "../../trust"
require_relative "../../visible"
require_relative "../../waiting"
require_relative "../../waiting/page"
require_relative "../outcome"

module Wf
  module Hooks
    module Kinds
      # A request to trust a workflow, for the runs `wf run` refused (Waiting).
      # Its key is <request id>@<project>. It trusts and starts nothing yet:
      # what's said on its item is left alone (14 and 15 read it).
      #
      # Besides every item's fields, its item has: digest, the code it's about;
      # runs, the ids of those it shows; posts, what the adapter said of wf's
      # posts on it; and too_long, when the code isn't shown, so nothing on it
      # can ever be an answer.
      class Trust < Kind
        NAME = "trust"

        # What the item says as it's closed.
        TRUSTED = "Trusted in wf"
        STARTED = "%<how>s. Started run %<run>s."
        NOT_STARTED = "%<how>s, but the run didn't start: %<why>s"
        SEVERAL = "%<how>s. Started %<n>d of %<all>d runs."
        EXPIRED = "Expired after 7 days. Nothing was trusted or started."
        GONE = "Closed: the project isn't where it was any more. Nothing was trusted or started."

        # What became of one run, of several; and why one that expired while
        # its code was trusted didn't start.
        LINE_STARTED = %(- %<run>s: %<workflow>s, "%<request>s")
        LINE_NOT_STARTED = %(- not started: %<workflow>s, "%<request>s": %<why>s)
        LINE_ASKED_ANEW = %(- waiting on a new request: %<workflow>s, "%<request>s": %<why>s)
        RUN_EXPIRED = "it expired after 7 days"

        # What a service might take for markup in a closing comment: formatting,
        # HTML, mentions, references, links.
        MARKUP = %r{[`*~\[\]<>@\\|&$]|#(?=\w)|(?<!\w)_|_(?!\w)|:(?=//)|(?<=\bwww)\.}i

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
            Outgoing.new(root: request["root"], key: key, body: { item: draft["item"] })
          end
        end

        def sent?(outgoing, items) = items.key?(outgoing.key)

        # Too long to show whole: to be trusted in wf.
        def instead(outgoing, result)
          short = @state.drafts[outgoing.key]["short"]
          outgoing.with(body: { item: short }) if result["too_long"] && outgoing.body[:item] != short
        end

        def forwarded(outgoing, item, result)
          draft = @state.drafts.delete(outgoing.key)
          item.merge!(draft.slice("digest", "runs"))
          item["too_long"] = true if outgoing.body[:item] == draft["short"]
          keep_posts(item, result)
        end

        # Adds the runs refused since, while the hook sends trust requests:
        # whether it posts them is the owner's to say.
        def update(key, item)
          request = find(key, item) or return []
          waiting.sent(request, item["forwarded_at"]) unless request["sent_at"]
          return [] unless sent_by_hook?

          asking(request).reject { |run| item["runs"].include?(run["id"]) }.map do |run|
            added = { id: run["id"], body: Waiting::Page.added(run, too_long: item["too_long"]) }
            ["add", { item: { key: key, ref: item["ref"] }, add: added }, ->(result) { added(item, run, result) }]
          end
        end

        def poll_fields(_key, item) = item["too_long"] ? {} : { react: true }

        # Its signals are left alone.
        def open(_key, _item) = nil

        # Nil while a run is being started, or waits for the daemon to.
        def ended(key, item)
          # One never sent whole has no digest, nor anything said on it.
          request = find(key, (item unless item["unfinished"])) or return lost(item)
          request = settled(key, request)
          case request["ended"]
          when "trusted" then closing("trusted", started(TRUSTED, request))
          when "expired" then trusted?(request) ? closing("trusted", started(TRUSTED, request)) : closing("expired", EXPIRED)
          when "gone" then closing("gone", GONE)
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
          return true unless item["gone_at"] && request["refused_at"].to_s >= item["gone_at"]

          @state.items.delete(key)
          waiting.sent(request, @clock.now.utc.iso8601, again: true)
          false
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

        def added(item, run, result)
          raise Refused, Hooks::Pass::TOO_LONG if result["too_long"]

          item["runs"] << run["id"]
          keep_posts(item, result)
        end

        def keep_posts(item, result)
          posts = result["posts"]
          item["posts"] = { **item["posts"].to_h, **posts } if posts.is_a?(Hash) && posts.any?
        end

        # The request, ended if its time is up or its runs have nowhere to run.
        def settled(key, request)
          return request if request["ended"]

          if waiting.expired?(request)
            waiting.change { nil } # expires it
          elsif !trusted?(request) && request["runs"].none? { |run| Waiting.held?(run) && File.directory?(run["dir"]) }
            waiting.end!(request, "gone", runs: "withdrawn")
          end
          find(key) || request
        end

        # The end of an item whose request wf has no more: it ended over 7 days
        # ago, or somebody removed it.
        def lost(item)
          return closing("trusted", "#{TRUSTED}.") if trusted?(item)

          closing("expired", EXPIRED) if @clock.now - Time.iso8601(item["forwarded_at"]) > Waiting::WEEK
        end

        # No answer is held on an item, to be dropped.
        def closing(kind, text) = Outcome::Ended.new(kind: kind, text: text, dropped: nil, via: nil)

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
          run["state"] == "started" ? format(STARTED, how: how, run: run["run"]) : format(NOT_STARTED, how: how, why: why(run))
        end

        def line(request, run)
          form = run["state"] == "started" ? LINE_STARTED : asked_anew?(request, run) ? LINE_ASKED_ANEW : LINE_NOT_STARTED
          format(form, run: run["run"], workflow: plain(run["workflow"]), request: plain(run["request"]), why: why(run))
        end

        def why(run)
          case run["state"]
          when "outdated" then Waiting::Start::CHANGED
          when "expired" then RUN_EXPIRED
          else plain(run["why"].to_s)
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
