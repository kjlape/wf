# frozen_string_literal: true

require_relative "../store"
require_relative "../signatures"
require_relative "../write_path"

module Wf
  module Actions
    # Answers the open human step of a run: everything `wf answer` does after
    # it parses its arguments and loads the key, shared with the TUI so the two
    # cannot drift apart. Finds the step, runs the write path's checks, signs
    # with `key`, and appends. Returns Ok(event) or Rejected(code, message);
    # an expected rejection never raises and records nothing. Callers render
    # the message unchanged. The store carries the clock for the event's ts.
    module Answer
      Ok = Data.define(:event)
      Rejected = Data.define(:code, :message)

      module_function

      def call(store:, run:, exit:, text:, key:)
        Ok.new(answer(store, run, exit, text.to_s, key))
      rescue WritePath::Rejected => e
        Rejected.new(e.code, e.message)
      end

      def answer(store, run, exit_name, text, key)
        reject WritePath::ENV_MISSING, "usage: wf answer [--run <id>] <exit> [text]" if exit_name.to_s.empty?
        reject WritePath::ENV_MISSING, "wf: there is no owner key. Run: wf owner init" unless key

        run ||= store.latest_run
        reject WritePath::BAD_STATE, "wf: no runs in #{store.root}." unless run
        events = begin
          store.events(run)
        rescue Store::Error => e
          reject WritePath::STORE_FAILED, "wf: cannot read run #{run}: #{e.message}"
        end
        reject WritePath::BAD_STATE, "wf: no run #{run} in #{store.root}." if events.empty?

        state = Signatures.project(events)
        bound = state.principals[Projection::OWNER]
        unless state.running? && state.turn_open && state.turn_role == Projection::OWNER && bound && !state.report
          reject WritePath::BAD_STATE, "wf: no owner step is waiting for an answer in run #{run}#{" (it is #{state.state})" unless state.running?}."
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
        reject WritePath::BAD_STATE, "wf: the run is not live (no runner holds #{store.lock_path})." unless store.live?

        payload = { "step" => state.step, "exit" => exit_name }
        if (why = Projection.report_rejection(state, { "author" => Projection::OWNER, "payload" => payload }))
          reject WritePath::BAD_STATE, "wf: #{why}."
        end

        begin
          store.append(run, type: "step.reported", author: Projection::OWNER,
                            payload: payload.merge("text_ref" => store.put_blob(text)), signer: key)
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
