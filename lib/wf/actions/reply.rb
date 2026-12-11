# frozen_string_literal: true

require_relative "../store"
require_relative "../signatures"
require_relative "../write_path"
require_relative "via"
require_relative "../views/support"
require_relative "../views/inbox"

module Wf
  module Actions
    # Answers an agent's open question in a run (cycle ask-the-owner 01,
    # decision A1): everything `wf reply` does after it parses its arguments
    # and loads the key, for the TUI to share as it shares Actions::Answer.
    # Appends one signed question.answered; the runner types the answer into
    # the agent's tab once it is idle. Returns Ok(event) or Rejected(code,
    # message); a rejection records nothing.
    #
    # pick: one of the question's options (cycle structured-questions 02), a
    # 1-based number (an Integer or a digit string) or a label matched in
    # full, ignoring case; the event records the option's own label, and text
    # is then an optional note. nil answers outside the options (or a
    # question without them).
    #
    # question: the id of the question the answer is for, when it was given
    # elsewhere a while ago (a hook's); refused once another is open, or none.
    # The answer is appended only to the very log that was checked.
    module Reply
      Ok = Data.define(:event)
      # stale: what it was for is over (WritePath::Stale).
      Rejected = Data.define(:code, :message, :stale) do
        def initialize(code:, message:, stale: false) = super
      end
      USAGE = "usage: wf reply [--run <id>] [--pick <n|label>] <text>"

      module_function

      def call(store:, run:, text:, key:, pick: nil, via: nil, question: nil)
        Ok.new(reply(store, run, text.to_s, key, pick, via, question))
      rescue Store::Moved # the log grew meanwhile: check it again
        retry
      rescue WritePath::Rejected => e
        Rejected.new(e.code, e.message, e.is_a?(WritePath::Stale))
      end

      def reply(store, run, text, key, pick = nil, via = nil, expected = nil)
        reject WritePath::ENV_MISSING, "wf: there is no owner key. Run: wf owner init" unless key

        run ||= asked_run(store, key)

        events = begin
          store.events(run)
        rescue Store::Error => e
          reject WritePath::STORE_FAILED, "wf: cannot read run #{run}: #{e.message}"
        end
        reject WritePath::BAD_STATE, "wf: no run #{run} in #{store.root}." if events.empty?

        state = Signatures.project(events)
        question = state.question
        unless question
          closed = state.closed_question
          reject_stale "wf: run #{run} has no open question" \
                       "#{" (it was asked in step #{closed[:step]}, which has ended)" if closed}."
        end
        if expected && question[:id] != expected
          reject_stale "wf: question #{expected} is no longer open in run #{run}."
        end
        bound = state.principals[Projection::OWNER]
        unless key.key_id == bound
          reject WritePath::NOT_ALLOWED, "wf: your owner key #{key.key_id} is not the key bound to run #{run} (#{bound})."
        end
        reject WritePath::BAD_SHAPE, "wf: the answer is empty." if pick.nil? && text.strip.empty?
        if text.bytesize > Store::BLOB_CAP
          reject WritePath::BAD_SHAPE, "wf: the answer is #{text.bytesize} bytes; the limit is #{Store::BLOB_CAP}."
        end
        if question[:answer_seq]
          reject_stale "wf: the question in run #{run} was already answered at ##{question[:answer_seq]}."
        end
        if (why = store.not_live_reason(run))
          reject WritePath::BAD_STATE, "wf: #{why}."
        end
        payload = { "question" => question[:id], "text_ref" => nil }
        payload["pick"] = resolve(pick, question[:options], run) unless pick.nil?
        payload["via"] = Via.payload(via) unless via.nil?

        begin
          payload["text_ref"] = store.put_blob(text)
          store.append(run, type: "question.answered", author: Projection::OWNER, payload: payload, signer: key,
                            after: expected && events.last["seq"])
        rescue Store::Moved
          raise
        rescue Store::Error => e
          reject WritePath::STORE_FAILED, "wf: could not record the answer: #{e.message}", "wf: run the same command again."
        end
      end

      # The label of the option pick names, or a refusal saying what was wrong.
      def resolve(pick, options, run)
        plain = "wf reply --run #{run} \"<text>\""
        if options.empty?
          reject WritePath::BAD_STATE, "wf: the question in run #{run} offers no options to pick; answer it with #{plain}."
        end
        name = pick.to_s.strip
        reject WritePath::BAD_SHAPE, "wf: --pick needs an option's number or label." if name.empty?
        if name.casecmp?("other")
          reject WritePath::BAD_SHAPE, "wf: other is not an option to pick; to answer outside the options, run #{plain}."
        end

        found = if name.match?(/\A\d+\z/)
                  n = name.to_i
                  options[n - 1] if n.between?(1, options.size)
                else
                  options.find { |o| o[:label].casecmp?(name) }
                end
        return found[:label] if found

        shown = name.match?(/\A\d+\z/) ? name.to_i.to_s : name.inspect
        reject WritePath::BAD_SHAPE, "wf: no option #{shown}; the options are:",
               *Views.option_lines(options).map { |l| "  #{l}" }, "wf: nothing was recorded."
      end

      # With no run: the one live run whose open question is bound to this
      # owner's key (the inbox's asked entries, from the same function).
      def asked_run(store, key)
        asked = Views.asked_of_owner(store).select { |a| a.bound_key_id == key.key_id }
        reject WritePath::BAD_STATE, "wf: no run has a question for the owner in #{store.root}." if asked.empty?
        return asked.first.run if asked.one?

        commands = asked.map { |a| Views::Inbox.reply_commands(a.run, a.options) }
        width = commands.map { |c| c.first.size }.max
        lines = asked.zip(commands).flat_map do |a, (cmd, other)|
          ["  #{cmd.ljust(width)}  # #{a.step}, #{a.role}: #{Views::Inbox.first_line(a.question)}",
           *("      or: #{other}" if other)]
        end
        reject WritePath::BAD_STATE, "wf: #{asked.size} runs have a question for the owner; name one:", *lines,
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
