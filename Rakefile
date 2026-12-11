# frozen_string_literal: true

require "rake/testtask"
require "shellwords"

# Files side by side, a process each (test/support/parallel.rb, with JOBS and
# SHARD). TEST=<file or glob> and TESTOPTS=<minitest args> as Rake::TestTask's.
desc "Run the tests"
task :test do
  files = FileList[ENV.fetch("TEST", "test/**/*_test.rb")]
  files = files.exclude("test/**/*_smoke_test.rb") unless ENV["TEST"]
  ruby "-Ilib", "-Itest", "test/support/parallel.rb", *files, "--", *ENV.fetch("TESTOPTS", "").shellsplit, verbose: false do |ok, _|
    exit 1 unless ok
  end
end

desc "Run the acceptance tests only"
Rake::TestTask.new(:at) do |t|
  t.libs << "lib" << "test"
  t.test_files = ["test/acceptance_test.rb"]
end

desc "Adapter smoke test against a real herdr (skips when herdr is absent)"
Rake::TestTask.new(:smoke) do |t|
  t.libs << "lib" << "test"
  t.test_files = ["test/herdr_smoke_test.rb"]
end

namespace :smoke do
  desc "Adapter smoke test against a real tmux, on an isolated -L server (skips when tmux is absent)"
  Rake::TestTask.new(:tmux) do |t|
    t.libs << "lib" << "test"
    t.test_files = ["test/tmux_smoke_test.rb"]
    t.warning = false
  end

  Rake::TestTask.new(:hooks) do |t|
    t.description = "Hook adapters against the real services (WF_SMOKE_GITHUB_REPO: a throwaway repo; " \
                    "WF_SMOKE_FIZZY_BOARD: a throwaway board; each skips without its setting and a login)"
    t.libs << "lib" << "test"
    t.test_files = FileList["test/adapter_*_smoke_test.rb"]
  end
end

task default: :test

namespace :e2e do
  desc "Reboot simulation with real agents in podman: power cycle, planned reboot, clean reboot, stop timeout " \
       "(spends agent turns; WF_SIM_KEEP=1 leaves the machine up, WF_SIM_CHECKS picks checks)"
  task :reboot do
    unless system("command -v podman >/dev/null 2>&1")
      puts "e2e:reboot skipped: podman is not on PATH"
      next
    end
    sim = File.expand_path("e2e/reboot-sim/sim", __dir__)
    checks = (ENV["WF_SIM_CHECKS"] || "power-cycle planned-reboot clean-reboot stop-timeout").split
    step = ->(*args) { system(sim, *args) or abort "e2e:reboot: sim #{args.join(" ")} failed" }
    begin
      system(sim, "down")
      %w[build up install-wf].each { |s| step.(s) }
      failed = checks.reject { |c| system(sim, "check", c) }
      abort "e2e:reboot: failed: #{failed.join(", ")}" unless failed.empty?
    ensure
      system(sim, "down") unless ENV["WF_SIM_KEEP"] == "1"
    end
  end
end
