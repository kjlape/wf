# frozen_string_literal: true

require_relative "../store"
require_relative "../signatures"
require_relative "../write_path"

module Wf
  module Actions
    # Dismisses a blocked run: one owner-signed run.dismissed in the run's own
    # log, so the inbox stops listing it while the log still says why it
    # blocked. Returns Ok(event) or Rejected(code, message), with WritePath's
    # codes; a rejection records nothing. No run lock: an ended run has no
    # runner writing its log, and Store#append takes the log's own flock.
    module Dismiss
      Ok = Data.define(:event)
      Rejected = Data.define(:code, :message)
      USAGE = "usage: wf dismiss <run> [text]"

      module_function

      def call(store:, run:, text:, key:)
        Ok.new(dismiss(store, run, text.to_s, key))
      rescue WritePath::Rejected => e
        Rejected.new(e.code, e.message)
      end

      def dismiss(store, run, text, key)
        reject WritePath::ENV_MISSING, USAGE if run.to_s.empty?
        reject WritePath::ENV_MISSING, "wf: there is no owner key. Run: wf owner init" unless key

        events = begin
          store.events(run)
        rescue Store::Error => e
          reject WritePath::STORE_FAILED, "wf: cannot read run #{run}: #{e.message}"
        end
        reject WritePath::BAD_STATE, "wf: no run #{run} in #{store.root}." if events.empty?

        s = Signatures.project(events)
        unless s.state == :blocked
          state = s.running? && store.live_run != run ? :stale : s.state
          reject WritePath::BAD_STATE, "wf: run #{run} is #{state}, not blocked; only a blocked run can be dismissed."
        end
        bound = s.principals[Projection::OWNER]
        reject WritePath::BAD_STATE, "wf: run #{run} has no owner key bound, so a dismissal could not be verified." unless bound
        unless key.key_id == bound
          reject WritePath::NOT_ALLOWED, "wf: your owner key #{key.key_id} is not the key bound to run #{run} (#{bound})."
        end
        reject WritePath::BAD_STATE, "wf: run #{run} was already dismissed at ##{s.dismissed[:seq]}." if s.dismissed
        if text.bytesize > Store::BLOB_CAP
          reject WritePath::BAD_SHAPE, "wf: the note is #{text.bytesize} bytes; the limit is #{Store::BLOB_CAP}."
        end

        begin
          note_ref = text.empty? ? "" : store.put_blob(text)
          store.append(run, type: "run.dismissed", author: Projection::OWNER, payload: { "note_ref" => note_ref },
                            signer: key)
        rescue Store::Error => e
          reject WritePath::STORE_FAILED, "wf: could not record the dismissal: #{e.message}", "wf: run the same command again."
        end
      end

      def reject(code, *lines)
        lines << "wf: nothing was recorded." if lines.size == 1
        raise WritePath::Rejected.new(code, lines.join("\n"))
      end
    end
  end
end
