# frozen_string_literal: true

require_relative "../clock"

module Wf
  class Daemon
    # Kills a live run as a crash would (cycle daemon D6), for `wf daemon
    # stop --now` and its timeout: SIGSTOP to the runner, so it starts no
    # script meanwhile; SIGTERM to the process group of each child
    # of the runner that leads its own group (a script step), SIGKILL to the
    # runner at once, then SIGKILL to those groups if they are still there
    # after GRACE seconds. The runner writes nothing: the run is left stale.
    module Kill
      GRACE = 5

      module_function

      # The runner's pid, from the run's lock file (`<pid> <run>`), or nil
      # when nobody holds the lock (a pid there may be anyone's by now) or it
      # names this process. Every ESRCH is ignored.
      def run(store, run, kill: Process.method(:kill), proc_dir: "/proc", grace: GRACE, clock: Clock.new)
        return nil unless store.live?(run)

        pid = File.read(store.run_lock_path(run)).split.first.to_i
        return nil unless pid.positive? && pid != Process.pid

        signal(kill, :STOP, pid) # so it starts no script while its children are read
        groups = children(pid, proc_dir).select { |c| leads_group?(c) }
        groups.each { |g| signal(kill, :TERM, -g) }
        signal(kill, :KILL, pid)
        reap(groups, kill, grace, clock)
        pid
      rescue SystemCallError
        nil
      end

      # The pids of pid's children: /proc/<pid>/task/*/children. None
      # without /proc.
      def children(pid, proc_dir)
        Dir.glob(File.join(proc_dir, pid.to_s, "task", "*", "children")).flat_map do |f|
          File.read(f).split.map(&:to_i)
        rescue SystemCallError
          []
        end.uniq
      end

      def leads_group?(pid)
        Process.getpgid(pid) == pid
      rescue SystemCallError
        false
      end

      # Waits up to grace seconds for the groups to go, then SIGKILLs any left.
      def reap(groups, kill, grace, clock)
        deadline = clock.now + grace
        until (left = groups.reject { |g| gone?(kill, -g) }).empty?
          return left.each { |g| signal(kill, :KILL, -g) } if clock.now >= deadline

          clock.sleep(0.05)
        end
      end

      def gone?(kill, target)
        kill.call(0, target)
        false
      rescue Errno::ESRCH
        true
      rescue Errno::EPERM
        false
      end

      def signal(kill, sig, target)
        kill.call(sig, target)
      rescue Errno::ESRCH
        nil
      end
    end
  end
end
