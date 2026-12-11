# frozen_string_literal: true

require "json"
require "open3"

module Wf
  module Hooks
    # A hook failing (PROTOCOL.md, "Results and failures"): its message is one
    # line for the owner.
    class Failed < StandardError; end

    # The adapter ran but answered {error}: for forward, about that one
    # question; for poll and close, about the call.
    class Refused < Failed; end

    # One adapter call (P2): the resolved adapter, run with no arguments in its
    # own process group and with wf's environment as it is, gets one JSON
    # request on stdin; its one JSON object on stdout is the result.
    module Call
      KILL_GRACE = 2

      def self.call(hook, verb, body, env:, timeout: 60, bundled: BUNDLED)
        path = Hooks.resolve(hook.adapter, env, bundled: bundled) or raise Failed, "adapter #{hook.adapter} not found"
        request = { protocol: 1, verb: verb, hook: { name: hook.name, settings: hook.settings }, **body }
        out, err, status = run(env, path, JSON.generate(request), timeout)
        unless status.success?
          how = status.exitstatus ? "exit #{status.exitstatus}" : "signal #{status.termsig}"
          raise Failed, [how, last_line(err)].compact.join(": ")
        end

        result = parse(out) or raise Failed, "not JSON: #{out.strip.lines.first.to_s.strip[0, 80]}"
        raise Refused, result["error"].to_s.lines.first.to_s.strip if result.key?("error")

        result
      end

      def self.run(env, path, input, timeout)
        Open3.popen3(env, path, pgroup: true, unsetenv_others: true) do |i, o, e, t|
          out = Thread.new { o.read }
          err = Thread.new { e.read }
          begin
            i.write(input)
          rescue Errno::EPIPE
            nil # the adapter did not read its request
          end
          i.close
          unless t.join(timeout)
            kill_group(t)
            raise Failed, "no result in #{timeout}s"
          end
          [utf8(out.value), utf8(err.value), t.value]
        ensure
          # The calling thread was killed (the daemon's stop): popen3 would
          # wait the adapter out.
          kill_group(t) if t.alive?
        end
      end

      # An adapter's output, UTF-8 whatever the locale; bytes that are not are
      # replaced, as the state file (JSON) takes only UTF-8.
      def self.utf8(text) = text.force_encoding("UTF-8").scrub

      def self.kill_group(thread)
        Process.kill("TERM", -thread.pid)
        return if thread.join(KILL_GRACE)

        Process.kill("KILL", -thread.pid)
        thread.join
      rescue Errno::ESRCH
        nil
      end

      def self.parse(out)
        result = JSON.parse(out)
        result if result.is_a?(Hash)
      rescue JSON::ParserError
        nil
      end

      def self.last_line(text) = text.to_s.lines.map(&:strip).reject(&:empty?).last
    end
  end
end
