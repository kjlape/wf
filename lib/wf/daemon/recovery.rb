# frozen_string_literal: true

module Wf
  class Daemon
    # Recovery (cycle daemon 08, D4, D7): at start, the daemon carries on the
    # runs it held that were live when it went down.
    class Recovery
      # `wf resume <run> --recover` was refused before it took the run: the
      # refusal's first line is recorded as run.not_resumed, holding the run's
      # lock just for it, so the inbox shows why the run stays stale. Nothing
      # is recorded for a run that is missing, live, ended or paused.
      def self.not_resumed!(store, run, message)
        return unless run && File.exist?(store.events_path(run))

        store.hold_run(run) do
          next unless Signatures.project(store.events(run)).running?

          reason = message.to_s.lines.first.to_s.chomp.delete_prefix("wf: ")
          store.append(run, type: "run.not_resumed", author: "runner",
                            payload: { "by" => "daemon", "cause" => "recover", "reason" => reason })
        end
      rescue Store::Error
        nil # someone else holds it: not ours to record
      end
    end
  end
end
