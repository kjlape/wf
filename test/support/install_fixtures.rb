# frozen_string_literal: true

require "fileutils"
require "monitor"
require "open3"
require "rbconfig"
require "tmpdir"

# What the install tests share within one test process, made once and on
# first use, and removed when the run ends. Tests only read it.
module InstallFixtures
  ROOT = File.expand_path("../..", __dir__)
  LOCK = Monitor.new

  module_function

  def dir
    LOCK.synchronize do
      @dir ||= File.realpath(Dir.mktmpdir("wf-test-install")).tap do |d|
        Minitest.after_run { FileUtils.rm_rf(d) }
      end
    end
  end

  # One cache directory for every install: a fresh HOME per test would also
  # mean a cold cache for whatever runs after `gem install` (version managers
  # like mise reshim then, rebuilding their cache from nothing each time).
  def cache_home
    LOCK.synchronize { @cache_home ||= FileUtils.mkdir_p(File.join(dir, "cache")).first }
  end

  # This checkout's wf.gem, built once.
  def wf_gem
    LOCK.synchronize do
      @wf_gem ||= File.join(dir, "wf.gem").tap do |gem|
        _, err, st = Open3.capture3(RbConfig.ruby, File.join(RbConfig::CONFIG["bindir"], "gem"), "build",
                                    "wf.gemspec", "--output", gem, chdir: ROOT)
        raise "gem build failed:\n#{err}" unless st.success?
      end
    end
  end

  # One wf installed by bin/install --local, for tests that only run it:
  # [the directory it is in (bin/wf, share/wf), what bin/install said].
  def installed
    LOCK.synchronize do
      @installed ||= begin
        home = FileUtils.mkdir_p(File.join(dir, "installed")).first
        out, err, st = Open3.capture3(install_env(home), RbConfig.ruby, File.join(ROOT, "bin", "install"), "--local",
                                      chdir: ROOT)
        raise "bin/install failed:\n#{out}\n#{err}" unless st.success?
        [home, out.freeze]
      end
    end
  end

  # wf's dependencies, the gems an offline install resolves.
  DEPS = %w[tty-cursor tty-reader tty-screen wisper].freeze

  # A GEM_HOME whose cache holds only wf's dependencies, for the installers
  # to see as this Ruby's (Gem.dir): `--local` copies every .gem in that
  # cache beside wf.gem and gem then reads each one, and the machine's may
  # hold over a hundred.
  def gem_home
    LOCK.synchronize do
      @gem_home ||= File.join(dir, "gem-home").tap do |home|
        cache = FileUtils.mkdir_p(File.join(home, "cache")).first
        DEPS.each { |n| FileUtils.cp(Dir[File.join(Gem.dir, "cache", "#{n}-[0-9]*.gem")].max, cache) }
      end
    end
  end

  # A directory holding a `mise` that does nothing, to put first on PATH
  # wherever wf is installed or updated. A Ruby that mise installed runs
  # `mise reshim` after each `gem install` (its rubygems plugin), a second
  # or so with a cold cache; wf's install never needs it.
  def stubs
    LOCK.synchronize do
      @stubs ||= FileUtils.mkdir_p(File.join(dir, "stubs")).first.tap do |stubs|
        File.write(File.join(stubs, "mise"), "#!/bin/sh\nexit 0\n")
        File.chmod(0o755, File.join(stubs, "mise"))
      end
    end
  end

  # PATH for the installers: the tests' own, behind the stubs.
  def path = [stubs, ENV.fetch("PATH")].join(File::PATH_SEPARATOR)

  def install_env(home)
    { "WF_PREFIX" => File.join(home, "share", "wf"), "WF_LINK_DIR" => File.join(home, "bin"), "HOME" => home,
      "XDG_CACHE_HOME" => cache_home, "GEM_HOME" => gem_home, "GEM_PATH" => [gem_home, *Gem.path].join(File::PATH_SEPARATOR),
      "PATH" => path }
  end
end
