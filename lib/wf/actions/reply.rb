# frozen_string_literal: true

require_relative "../store"
require_relative "../signatures"
require_relative "../write_path"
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
      Rejected = Data.define(:code, :message)
      USAGE = "usage: wf reply [--run <id>] [--pick <n|label>] <text>"

      module_function

      def call(store:, run:, text:, key:, pick: nil, via: nil, question: nil)
        Ok.new(reply(store, run, text.to_s, key, pick, via, question))
      rescue Store::Moved # the log grew meanwhile: check it again
        retry
      rescue WritePath::Rejected => e
        Rejected.new(e.code, e.message)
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
          reject WritePath::BAD_STATE, "wf: run #{run} has no open question" \
                                       "#{" (it was asked in step #{closed[:step]}, which has ended)" if closed}."
        end
        if expected && question[:id] != expected
          reject WritePath::BAD_STATE, "wf: question #{expected} is no longer open in run #{run}."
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
          reject WritePath::BAD_STATE, "wf: the question in run #{run} was already answered at ##{question[:answer_seq]}."
        end
        if (why = store.not_live_reason(run))
          reject WritePath::BAD_STATE, "wf: #{why}."
        end
        payload = { "question" => question[:id], "text_ref" => nil }
        payload["pick"] = resolve(pick, question[:options], run) unless pick.nil?
        payload["via"] = via_payload(via) unless via.nil?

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

      # via as the payload records it, or a refusal saying what was wrong.
      def via_payload(via)
        field = ->(name) { via[name.to_sym] || via[name] if via.is_a?(Hash) }
        if %w[hook author].any? { |f| !field.(f).is_a?(String) || field.(f).strip.empty? }
          reject WritePath::BAD_SHAPE, "wf: the answer's via needs a hook and an author."
        end
        %w[hook author url].to_h do |f|
          value = field.(f)
          reject WritePath::BAD_SHAPE, "wf: the answer's via #{f} is not a string." unless value.nil? || value.is_a?(String)
          if value && value.bytesize > Store::INLINE_CAP
            reject WritePath::BAD_SHAPE, "wf: the answer's via #{f} is #{value.bytesize} bytes; " \
                                         "the limit is #{Store::INLINE_CAP}."
          end
          [f, value]
        end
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

      def reject(code, *lines)
        lines << "wf: nothing was recorded." if lines.size == 1
        raise WritePath::Rejected.new(code, lines.join("\n"))
      end
    end
  end
end
