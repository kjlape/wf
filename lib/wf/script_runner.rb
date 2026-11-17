# frozen_string_literal: true

require "open3"
require_relative "store"

module Wf
  # Runs one script step's command: `/bin/sh -c <command>` in its own process
  # group, JSON on stdin, stdout and stderr captured. Waits with Thread#join
  # (no clock reads, no sleeping); on timeout the whole process group is
  # killed. Injectable so the runner never spawns processes itself.
  class ScriptRunner
    Result = Struct.new(:rc, :signal, :timed_out, :stdout, :stderr, :truncated, keyword_init: true)

    # Leave room in the blob for the truncation marker.
    CAP = Store::BLOB_CAP - 256
    KILL_GRACE = 5
    DRAIN_GRACE = 10

    def call(command:, cwd:, env:, stdin:, timeout:)
      Open3.popen3(env, "/bin/sh", "-c", command, chdir: cwd, pgroup: true) do |i, o, e, t|
        out = Thread.new { o.read }
        err = Thread.new { e.read }
        begin
          i.write(stdin)
        rescue Errno::EPIPE
          nil # the script did not read its input
        end
        i.close

        timed_out = t.join(timeout).nil?
        kill_group(t) if timed_out
        status = t.value
        # A background child can hold the pipes open after the script exits.
        kill_group(t) unless out.join(DRAIN_GRACE) && err.join(DRAIN_GRACE)
        stdout, cut_out = clip(out.value)
        stderr, cut_err = clip(err.value)
        Result.new(rc: status.exitstatus, signal: status.termsig, timed_out: timed_out, stdout: stdout,
                   stderr: stderr, truncated: cut_out || cut_err)
      end
    end

    private

    def kill_group(thread)
      Process.kill("TERM", -thread.pid)
      return if thread.join(KILL_GRACE)

      Process.kill("KILL", -thread.pid)
      thread.join
    rescue Errno::ESRCH
      nil
    end

    # Keeps the tail, which is where test summaries are.
    def clip(text)
      text = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub
      return [text, false] if text.bytesize <= CAP

      tail = text.byteslice(text.bytesize - CAP, CAP).scrub
      ["[wf: output truncated; #{text.bytesize - CAP} bytes dropped from the start]\n#{tail}", true]
    end
  end
end
