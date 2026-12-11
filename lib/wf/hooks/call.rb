# frozen_string_literal: true

require "json"
require "open3"

module Wf
  module Hooks
    # A hook failing (PROTOCOL.md, "Results and failures"): its message is one
    # line for the owner. ref and url: the item a failed forward left on the
    # service, unfinished, if its adapter says.
    class Failed < StandardError
      attr_reader :ref, :url

      def initialize(message = nil, ref: nil, url: nil)
        super(message)
        @ref = ref
        @url = url
      end
    end

    # The adapter ran but answered {error}: for forward, about that one
    # question; for poll and close, about the call.
    class Refused < Failed; end

    # No result before the call's deadline.
    class TimedOut < Failed; end

    # One adapter call (P2): the resolved adapter, run with no arguments in its
    # own process group and with wf's environment as it is, gets one JSON
    # request on stdin; its one JSON object on stdout is the result.
    module Call
      KILL_GRACE = 2

      def self.call(hook, verb, body, env:, protocol: 1, timeout: 60, bundled: BUNDLED)
        path = Hooks.resolve(hook.adapter, env, bundled: bundled) or raise Failed, "adapter #{hook.adapter} not found"
        request = { protocol: protocol, verb: verb, hook: { name: hook.name, settings: hook.settings }, **body }
        out, err, status = run(env, path, JSON.generate(request), timeout)
        unless status.success?
          how = status.exitstatus ? "exit #{status.exitstatus}" : "signal #{status.termsig}"
          raise Failed.new([how, last_line(err)].compact.join(": "), **left(parse(out)))
        end

        result = parse(out) or raise Failed, "not JSON: #{out.strip.lines.first.to_s.strip[0, 80]}"
        raise Refused.new(result["error"].to_s.lines.first.to_s.strip, **left(result)) if result.key?("error")

        result
      end

      # The item a failed call's result names, for its Failed.
      def self.left(result)
        ref, url = result&.values_at("ref", "url")
        return {} unless ref.is_a?(String) && !ref.empty?

        { ref: ref, url: (url if url.is_a?(String)) }
      end

      # One deadline for the whole exchange: writing the request, waiting and
      # reading the output, which a child the adapter left behind can hold
      # open after it. The calling thread may be killed at any point (the
      # daemon's stop): a kill waits until the adapter is spawned and the
      # ensure that ends it is in place, and until that ensure is done.
      def self.run(env, path, input, timeout)
        deadline = monotonic + timeout
        Thread.handle_interrupt(Object => :never) do
          Open3.popen3(env, path, pgroup: true, unsetenv_others: true) do |i, o, e, t|
            pipes = []
            ended = false
            Thread.handle_interrupt(Object => :immediate) do
              pipes << Thread.new { write(i, input) }
              pipes << (out = Thread.new { o.read })
              pipes << (err = Thread.new { e.read })
              ended = [*pipes, t].all? { |th| th.join([deadline - monotonic, 0].max) }
              raise TimedOut, "no result in #{timeout}s" unless ended

              [utf8(out.value), utf8(err.value), t.value]
            end
          ensure
            # popen3 would wait the adapter out.
            kill_group(t) unless ended
            pipes&.each(&:kill)&.each(&:join)
          end
        end
      end

      def self.write(pipe, input)
        pipe.write(input)
        pipe.close
      rescue Errno::EPIPE
        nil # the adapter did not read its request
      end

      def self.monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      # An adapter's output, UTF-8 whatever the locale; bytes that are not are
      # replaced, as the state file (JSON) takes only UTF-8.
      def self.utf8(text) = text.force_encoding("UTF-8").scrub

      # Ends the adapter and whatever it left running: TERM, then KILL for
      # what is still there after the grace.
      def self.kill_group(thread)
        Process.kill("TERM", -thread.pid)
        deadline = monotonic + KILL_GRACE
        while monotonic < deadline
          Process.kill(0, -thread.pid)
          sleep 0.02
        end
        Process.kill("KILL", -thread.pid)
        thread.join
      rescue Errno::ESRCH, Errno::EPERM
        nil # none left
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
