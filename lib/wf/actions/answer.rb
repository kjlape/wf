# frozen_string_literal: true

require_relative "../store"
require_relative "../signatures"
require_relative "../write_path"
require_relative "via"
require_relative "../views/support"
require_relative "../views/inbox"

module Wf
  module Actions
    # Answers the open human step of a run: everything `wf answer` does after
    # it parses its arguments and loads the key, shared with the TUI so the two
    # cannot drift apart. Finds the step, runs the write path's checks, signs
    # with `key`, and appends. Returns Ok(event) or Rejected(code, message);
    # an expected rejection never raises and records nothing. Callers render
    # the message unchanged. The store carries the clock for the event's ts.
    #
    # via: {hook, author, url} of an answer given through a hook.
    #
    # turn: the event id of the runner's turn.started that opened the visit the
    # answer is for, when it was given elsewhere a while ago (a hook's); refused
    # once that visit is over, though the run be waiting in the same step again.
    # The answer is then appended only to the very log that was checked.
    module Answer
      Ok = Data.define(:event)
      # stale: what it was for is over (WritePath::Stale).
      Rejected = Data.define(:code, :message, :stale) do
        def initialize(code:, message:, stale: false) = super
      end

      module_function

      def call(store:, run:, exit:, text:, key:, via: nil, turn: nil)
        Ok.new(answer(store, run, exit, text.to_s, key, via, turn))
      rescue Store::Moved # the log grew meanwhile: check it again
        retry
      rescue WritePath::Rejected => e
        Rejected.new(e.code, e.message, e.is_a?(WritePath::Stale))
      end

      def answer(store, run, exit_name, text, key, via = nil, turn = nil)
        reject WritePath::ENV_MISSING, "usage: wf answer [--run <id>] <exit> [text]" if exit_name.to_s.empty?
        reject WritePath::ENV_MISSING, "wf: there is no owner key. Run: wf owner init" unless key

        run ||= waiting_run(store, key)
        events = begin
          store.events(run)
        rescue Store::Error => e
          reject WritePath::STORE_FAILED, "wf: cannot read run #{run}: #{e.message}"
        end
        reject WritePath::BAD_STATE, "wf: no run #{run} in #{store.root}." if events.empty?

        state = Signatures.project(events)
        unless turn.nil? || open_visit?(events, state, turn)
          reject_stale "wf: step #{visited(events, turn) || state.step} is no longer waiting for that answer in run #{run}."
        end
        bound = state.principals[Projection::OWNER]
        unless state.running? && state.turn_open && state.turn_role == Projection::OWNER && bound && !state.report
          reject_stale "wf: no owner step is waiting for an answer in run #{run}#{" (it is #{state.state})" unless state.running?}."
        end
        unless key.key_id == bound
          reject WritePath::NOT_ALLOWED, "wf: your owner key #{key.key_id} is not the key bound to run #{run} (#{bound})."
        end
        unless state.exits.include?(exit_name)
          reject WritePath::NOT_ALLOWED, "wf: exit \"#{exit_name}\" is not allowed in step \"#{state.step}\". " \
                                         "Allowed: #{state.exits.join(", ")}."
        end

        if text.bytesize > Store::BLOB_CAP
          reject WritePath::BAD_SHAPE, "wf: the answer is #{text.bytesize} bytes; the limit is #{Store::BLOB_CAP}."
        end
        if (why = store.not_live_reason(run))
          reject WritePath::BAD_STATE, "wf: #{why}."
        end

        payload = { "step" => state.step, "exit" => exit_name }
        if (why = Projection.report_rejection(state, { "author" => Projection::OWNER, "payload" => payload }))
          reject WritePath::BAD_STATE, "wf: #{why}."
        end
        payload["via"] = Via.payload(via) unless via.nil?

        begin
          store.append(run, type: "step.reported", author: Projection::OWNER,
                            payload: payload.merge("text_ref" => store.put_blob(text)), signer: key,
                            after: turn && events.last["seq"])
        rescue Store::Moved
          raise
        rescue Store::Error => e
          reject WritePath::STORE_FAILED, "wf: could not record the answer: #{e.message}", "wf: run the same command again."
        end
      end

      # Whether the visit that turn opened is the one open now: the run's last
      # turn, the owner's, with no answer yet. A paused run's is.
      def open_visit?(events, state, turn)
        last = events.reverse_each.find { |e| turn_started?(e) }
        last && last["id"] == turn && state.turn_open && state.turn_role == Projection::OWNER && !state.report
      end

      # The step of the visit that turn opened, or nil when no turn has that id.
      def visited(events, turn)
        i = events.index { |e| turn_started?(e) && e["id"] == turn } or return
        events.first(i).reverse_each.find { |e| e["author"] == Projection::RUNNER && e["type"] == "step.entered" }&.dig("payload", "to")
      end

      def turn_started?(event) = event["author"] == Projection::RUNNER && event["type"] == "turn.started"

      # With no --run: the one run waiting on this owner's key. A run bound to
      # another key could not take this answer, so it is not counted.
      def waiting_run(store, key)
        waiting = Views.waiting_on_owner(store).select { |w| w.bound_key_id == key.key_id }
        reject WritePath::BAD_STATE, "wf: no run is waiting on the owner in #{store.root}." if waiting.empty?
        return waiting.first.run if waiting.one?

        commands = waiting.map { |w| "wf answer --run #{w.run} #{w.exits.join("|")}" }
        width = commands.map(&:size).max
        lines = waiting.zip(commands).map do |w, cmd|
          note = [w.step, Views::Inbox.first_line(w.question)].reject(&:empty?).join(": ")
          "  #{cmd.ljust(width)}  # #{note}"
        end
        reject WritePath::BAD_STATE, "wf: #{waiting.size} runs are waiting on the owner; name one:", *lines,
               "wf: nothing was recorded."
      end

      def reject(code, *lines, as: WritePath::Rejected)
        lines << "wf: nothing was recorded." if lines.size == 1
        raise as.new(code, lines.join("\n"))
      end

      def reject_stale(*lines) = reject(WritePath::BAD_STATE, *lines, as: WritePath::Stale)
    end
  end
end
