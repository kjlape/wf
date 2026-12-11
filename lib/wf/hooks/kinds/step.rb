# frozen_string_literal: true

require "digest"
require_relative "../../projection"
require_relative "../../render"
require_relative "../../signatures"
require_relative "../../visible"
require_relative "../../actions/answer"
require_relative "../../views/support"
require_relative "../answers"
require_relative "../outcome"

module Wf
  module Hooks
    module Kinds
      # A run waiting at an owner step. An item is for one visit to the step:
      # its key is <run>:<seq>@<project>, seq that of the runner's turn.started
      # that opened the visit, which a resume or a detach does not repeat. Its
      # answer is recorded with Actions::Answer, as the owner's, and only on
      # that visit.
      class Step < Kind
        NAME = "step"

        # What the item says.
        RESULT = "### %<step>s (%<exit>s)" # as Render's
        REQUEST = "The run's request:"
        REPORT = "The latest report (%<step>s, %<exit>s):"
        NO_TEXT = "(no text)"
        HOW = "👍 the answer you pick, below. To add a note, comment first, then 👍 the answer. " \
              "A comment without a 👍 does nothing."
        TOO_LONG = "This is too long to show here, so it can't be answered here. Answer it in wf: wf answer --run %<run>s %<exits>s"

        # What is noted of a signal that answers nothing, and of a held answer
        # that is dropped.
        OWN_COMMENT = "a step is answered by a 👍 on one of its exits"
        ANSWERED = "the step was already answered"
        ENDED = "the step already ended"
        WHY_VIA = "the step was answered via %<hook>s"
        WHY_HERE = "the step was answered in wf"

        # One visit, from its run's log. report: its answer as the projection
        # keeps it, or nil; ended_by: the runner's event that ended it, or nil.
        Visit = Struct.new(:step, :exits, :report, :ended_by) do
          def open? = report.nil? && ended_by.nil?
        end
        ENDS = %w[step.entered turn.started run.ended].freeze

        def name = NAME
        def sends = "steps"
        def protocol = 2

        # Every run waiting at a step of the owner key's owner, in every
        # project on the machine.
        def outgoing
          each_project do |store, project, runs|
            runs.sort_by { |run, _, _, started_at| [started_at, run] }.reverse.filter_map { |run| going_out(store, project, run) }
          end
        end

        def sent?(outgoing, items) = out_already?(outgoing, items)
        def follow(items) = follow_roots(items, "turn.started")

        # Too long to show whole: its question, to be answered in wf.
        def instead(outgoing, result)
          item = outgoing.body[:item]
          return if !result["too_long"] || item[:choices].empty?

          outgoing.with(body: { item: short(item) })
        end

        # An item without choices can't be answered on the service.
        def forwarded(outgoing, item, _result)
          item["no_choices"] = true if outgoing.body[:item][:choices].empty?
        end

        def open(key, item)
          visit = visit(store_of(item).events(run_of(key)), id_of(key)) or return

          Target.new(open: visit.open?, options: item["no_choices"] ? 0 : visit.exits.size, about: visit)
        rescue StandardError
          nil # the run's log can't be read now; the next pass tries again
        end

        # Only a 👍 on an exit answers, so one on one's own comment is set
        # aside before the rules choose the first.
        def decide(signals, target, held:)
          return { answer: nil, ignored: [], since: nil } if target.options.zero?

          own, rest = signals.partition { |s| own_comment?(s, signals) }
          decided = Answers.decide(rest, whitelist: @hook.whitelist, options: target.options, held: held)
          own = own.map { |s| { id: Answers.id(s), author: s["by"], why: OWN_COMMENT } }
          { **decided, ignored: own + decided[:ignored] }
        end

        # Held while the run isn't live. A refusal is its first line, unless
        # the run just stopped.
        def record(key, item, said, _reading)
          store = store_of(item)
          return :hold unless goes_on?(store, key)

          exits = visit(store.events(run_of(key)), id_of(key)).exits
          result = Actions::Answer.call(store: store, run: run_of(key), exit: exits[said["pick"] - 1], text: said["text"],
                                        key: @key, via: said["via"], turn: id_of(key))
          return :recorded unless result.is_a?(Actions::Answer::Rejected)
          return if result.code == WritePath::STORE_FAILED # the next pass tries again

          goes_on?(store, key) ? result.message.lines.first.strip : :hold
        rescue Store::Error, SystemCallError
          nil # the run's store can't be read now; the next pass tries again
        end

        # Not for the answer this hook recorded, still reported by the service.
        def late(_key, target, answer)
          report = target.about.report or return ENDED
          via = report["via"] || {}
          ANSWERED unless [via[:hook], via[:author]] == [@hook.name, answer[:author]]
        end

        # Nil too when the run's log can't be read now; the next pass tries
        # again.
        def ended(key, item)
          visit = visit(store_of(item).events(run_of(key)), id_of(key))
          return if visit.nil? || visit.open?
          return answered(visit.report) if visit.report

          if visit.ended_by["type"] == "run.ended"
            Outcome.ended("run_ended", format(Outcome::RUN_ENDED, state: visit.ended_by.dig("payload", "cause")),
                          Outcome::WHY_RUN_ENDED)
          else
            Outcome.ended("step_ended", format(Outcome::STEP_ENDED, step: visit.step), Outcome::WHY_STEP_ENDED)
          end
        rescue StandardError
          nil
        end

        private

        # The run's Outgoing, when it waits at a step of the owner's. One that
        # can't be read now is not forwarded, and the next pass tries again.
        def going_out(store, project, run)
          id, events, state, = run
          return unless Views.waiting?(state) && state.principals[Projection::OWNER] == @key.key_id

          waiting, = Views.waiting_on_owner(store, [run])
          return unless waiting

          key = "#{waiting.turn}@#{project}"
          Outgoing.new(root: store.root, key: key, body: { item: item(store, project, key, waiting, events, state) })
        rescue SystemCallError => e
          opened = events.reverse_each.find { |ev| ev["author"] == Projection::RUNNER && ev["type"] == "turn.started" }
          out = Outgoing.new(root: store.root, key: "#{opened["id"]}@#{project}", body: nil)
          @refuse.(out.key, "cannot read run #{id}: #{Hooks.reason(e)}") unless sent?(out, @state.out)
          nil
        end

        # A blob of the run's that is missing, or isn't what was written.
        class Unread < StandardError; end

        # The item a forward sends. Every word of it that isn't wf's is made
        # visible, and is shown exactly as it's written, so that none of it can
        # hide or pass for wf's. With anything in it that is lost, it's the short one.
        def item(store, project, key, waiting, events, state)
          item = { kind: NAME, key: key, project: project, title: Visible.call(waiting.step), body: [],
                   choices: waiting.exits.map { |label| { label: Visible.call(label) } } }
          turn = events.find { |e| e["id"] == waiting.turn }["payload"]
          question = question(store, turn)
          title = Visible.call(question).strip.lines.first.to_s.strip
          item[:title] = title unless title.empty?
          asked, about_results = asked(turn, question)
          body = [blob_block(asked), *about_results, *results(store, turn, state, question), *request_and_report(store, events, state),
                  { text: ["run #{waiting.run}", project, state.workflow, waiting.step].join(" · ") }, { text: HOW }]
          { **item, body: body.map { |block| block.transform_values { |v| Visible.call(v) } } }
        rescue Unread
          short(item)
        end

        # The item without what it shows or its exits, which only wf can take.
        def short(item)
          exits = item[:choices].map { |c| c[:label] }.join("|")
          { **item, body: [{ text: format(TOO_LONG, run: Hooks.run_of(item[:key]), exits: exits) }], choices: [] }
        end

        # What the step asks: its prompt, up to the results it shows.
        def question(store, turn) = whole(store, turn[turn["shows"] ? "opening_ref" : "prompt_ref"])

        # That, as the question itself and wf's own lines after it, about the
        # results.
        def asked(turn, question)
          at = question.rindex("\n\n#{Render::CHOSEN}\n") if turn["shows"]
          at ? [question[0...at], [{ text: question[at..].strip }]] : [question, []]
        end

        # The results it shows (shows:), in full. The prompt may have only a
        # result's opening, and the log of an older wf doesn't say whose.
        def results(store, turn, state, question)
          raise Unread if !turn["shows"] && question.scrub.match?(Render::EARLIER_CUT)

          turn["shows"].to_a.flat_map do |id|
            report = state.completed.find { |c| c["id"] == id } or raise Unread
            shown(store, format(RESULT, **said(report)), report["text_ref"])
          end
        end

        # The run's request, and its latest report.
        def request_and_report(store, events, state)
          request = events.find { |e| e["type"] == "run.started" }&.dig("payload", "request_ref")
          report = state.completed.last
          [*shown(store, REQUEST, request), *(shown(store, format(REPORT, **said(report)), report["text_ref"]) if report)]
        end

        def said(report) = { step: report["step"], exit: report["exit"] }

        # A heading and a blob under it.
        def shown(store, heading, ref)
          text = ref ? whole(store, ref) : ""
          [{ text: heading }, blob_block(text)]
        end

        def blob_block(text) = text.scrub.strip.empty? ? { text: NO_TEXT } : { literal: text }

        # A blob's text, or Unread unless that is what was written.
        def whole(store, ref)
          text = store.blob(ref)
          Digest::SHA256.hexdigest(text) == ref ? text : raise(Unread)
        rescue Store::Error
          raise Unread
        end

        # A whitelisted 👍 on its giver's own comment. (Answers notes others'.)
        def own_comment?(signal, signals)
          return false unless signal["kind"] == "thumbs_up" && @hook.whitelist.any? { |w| Hooks.same_name?(w, signal["by"]) }

          on = signals.find { |s| s["kind"] == "comment" && s["id"] == signal["comment_id"] }
          !on.nil? && !on["option"] && Hooks.same_name?(on["author"], signal["by"])
        end

        # Whether the run can take an answer now. Not a paused run, though its
        # runner hold the lock a moment longer.
        def goes_on?(store, key)
          run = run_of(key)
          store.live?(run) && Signatures.project(store.events(run)).running?
        end

        def answered(report)
          via = report["via"]
          outcome = Outcome.answered({ via: via, pick: report["exit"] }, @hook.name, nil)
          why = via ? format(WHY_VIA, hook: via[:hook]) : WHY_HERE
          outcome.with(dropped: format(Outcome::DROPPED, why: why))
        end

        # The visit that the event id opened, or nil when it opened none: the
        # log is gone, or not that run's. The projection keeps only the open
        # turn, so this watches it fold.
        def visit(events, id)
          verified = Signatures.verified(events)
          state = Projection.initial
          visit = nil
          events.each do |e|
            Projection.apply!(state, e, verified)
            runners = e["author"] == Projection::RUNNER
            if e["id"] == id
              return unless runners && e["type"] == "turn.started" && state.turn_role == Projection::OWNER

              visit = Visit.new(state.step, state.exits)
            elsif visit && runners && ENDS.include?(e["type"])
              visit.ended_by = e
              return visit
            elsif visit
              visit.report ||= state.report
            end
          end
          visit
        end
      end
    end
  end
end
