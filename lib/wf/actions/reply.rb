# frozen_string_literal: true

require_relative "../store"
require_relative "../signatures"
require_relative "../write_path"

module Wf
  module Actions
    # Answers an agent's open question in a run (cycle ask-the-owner 01,
    # decision A1): everything `wf reply` does after it parses its arguments
    # and loads the key, for the TUI to share as it shares Actions::Answer.
    # Appends one signed question.answered; the runner types the answer into
    # the agent's tab once it is idle. Returns Ok(event) or Rejected(code,
    # message); a rejection records nothing.
    module Reply
      Ok = Data.define(:event)
      Rejected = Data.define(:code, :message)
      USAGE = "usage: wf reply --run <id> <text>"

      module_function

      def call(store:, run:, text:, key:)
        Ok.new(reply(store, run, text.to_s, key))
      rescue WritePath::Rejected => e
        Rejected.new(e.code, e.message)
      end

      def reply(store, run, text, key)
        reject WritePath::ENV_MISSING, USAGE if run.to_s.empty?
        reject WritePath::ENV_MISSING, "wf: there is no owner key. Run: wf owner init" unless key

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
        bound = state.principals[Projection::OWNER]
        unless key.key_id == bound
          reject WritePath::NOT_ALLOWED, "wf: your owner key #{key.key_id} is not the key bound to run #{run} (#{bound})."
        end
        reject WritePath::BAD_SHAPE, "wf: the answer is empty." if text.strip.empty?
        if text.bytesize > Store::BLOB_CAP
          reject WritePath::BAD_SHAPE, "wf: the answer is #{text.bytesize} bytes; the limit is #{Store::BLOB_CAP}."
        end
        if question[:answer_seq]
          reject WritePath::BAD_STATE, "wf: the question in run #{run} was already answered at ##{question[:answer_seq]}."
        end
        if (why = store.not_live_reason(run))
          reject WritePath::BAD_STATE, "wf: #{why}."
        end

        begin
          store.append(run, type: "question.answered", author: Projection::OWNER,
                            payload: { "question" => question[:id], "text_ref" => store.put_blob(text) }, signer: key)
        rescue Store::Error => e
          reject WritePath::STORE_FAILED, "wf: could not record the answer: #{e.message}", "wf: run the same command again."
        end
      end

      def reject(code, *lines)
        lines << "wf: nothing was recorded." if lines.size == 1
        raise WritePath::Rejected.new(code, lines.join("\n"))
      end
    end
  end
end
