# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# No test reaches the developer's tmux server. A plain `tmux` (no -L or -S)
# talks to the server $TMUX names, else to $TMUX_TMPDIR/tmux-<uid>/default,
# and Open3 finds `tmux` on the test process's PATH whatever env the child is
# given; so a developer who runs the suite inside tmux once had tests open
# windows on their own server.
#
# suite! (test_helper): the test process drops TMUX and TMUX_PANE, sets
# TMUX_TMPDIR to a directory of its own, and puts first on PATH a `tmux` that
# runs the real one with that TMUX_TMPDIR, dropping a TMUX that names a socket
# outside it, whatever env it was handed (an -L server, as rake smoke:tmux
# starts, lands there too). After the run, the servers there are killed and
# the directory removed.
#
# child! (the fixtures a test spawns, often with a cut-down env): no TMUX or
# TMUX_PANE, and a TMUX_TMPDIR that is a real directory, since tmux falls
# back to /tmp when it is not (a shared wf-test-tmux-<uid> when the child was
# given none).
module WfTestNoTmux
  class << self
    attr_reader :dir, :real_tmux

    def suite!
      @real_tmux = which("tmux")
      @dir = File.realpath(Dir.mktmpdir("wf-tmux"))
      ENV.delete("TMUX")
      ENV.delete("TMUX_PANE")
      ENV["TMUX_TMPDIR"] = @dir
      shim! if @real_tmux
      Minitest.after_run { cleanup }
    end

    def child!
      ENV.delete("TMUX")
      ENV.delete("TMUX_PANE")
      return if File.directory?(ENV.fetch("TMUX_TMPDIR", ""))

      # One directory for every such child, kept: a daemon's child is often
      # killed, which runs no at_exit.
      dir = File.join(Dir.tmpdir, "wf-test-tmux-#{Process.uid}")
      FileUtils.mkdir_p(dir, mode: 0o700)
      ENV["TMUX_TMPDIR"] = dir
    end

    private

    def which(name)
      ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).map { |d| File.join(d, name) }
         .find { |f| File.file?(f) && File.executable?(f) }
    end

    def shim!
      bin = File.join(@dir, "bin")
      FileUtils.mkdir_p(bin)
      File.write(File.join(bin, "tmux"), <<~SH)
        #!/bin/sh
        # The suite's tmux (test/support/no_tmux.rb).
        export TMUX_TMPDIR='#{@dir}'
        case "${TMUX-}" in
          '#{@dir}'/*) ;;
          *) unset TMUX TMUX_PANE ;;
        esac
        exec '#{@real_tmux}' "$@"
      SH
      File.chmod(0o755, File.join(bin, "tmux"))
      ENV["PATH"] = [bin, ENV.fetch("PATH", nil)].compact.join(File::PATH_SEPARATOR)
    end

    def cleanup
      sockets = File.join(@dir, "tmux-#{Process.uid}")
      Dir.glob(File.join(sockets, "*")).each do |sock|
        system({ "TMUX" => nil, "TMUX_PANE" => nil }, @real_tmux, "-S", sock, "kill-server", err: File::NULL) if @real_tmux
      end
      FileUtils.rm_rf(@dir)
    end
  end
end
