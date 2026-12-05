# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "rubygems/package"
require "tmpdir"
require "time"

module Wf
  # Installs a built wf.gem onto the owner's PATH with its own Ruby: the gem
  # and its dependencies go into their own GEM_HOME, and a shim runs it with
  # `ruby`, whatever the project wf is run in pins or lacks. It needs no git
  # and no checkout, so a release installs the same way a checkout does;
  # bin/install (a checkout) and bin/install-gem (a release) only differ in
  # how they come by the gem and the build label.
  class Install
    Failed = Class.new(StandardError)

    # local: resolve dependencies only from .gem files in `caches` (default
    # this Ruby's gem cache), offline.
    # link_dir: nil leaves the wf link alone (an update: it already points at
    # the shim, which is rewritten in place).
    def initialize(gem:, build:, prefix:, link_dir: nil, local: false, caches: nil, ruby: RbConfig.ruby, from: nil)
      @gem = File.expand_path(gem)
      @build = build
      @prefix = File.expand_path(prefix)
      @link_dir = link_dir && File.expand_path(link_dir)
      @local = local
      @caches = caches || [File.join(Gem.dir, "cache")]
      @ruby = ruby
      @from = from || @gem
    end

    # The version installed: the gem's own, not this file's.
    def version
      @version ||= Gem::Package.new(@gem).spec.version.to_s
    end

    def gem_home = File.join(@prefix, "versions", "#{version}-#{@build}")
    def shim = File.join(@prefix, "bin", "wf")
    def link = @link_dir ? File.join(@link_dir, "wf") : shim

    # Installs, and returns what to tell the owner, one line each.
    def call
      install_gem
      gem_dir = File.join(gem_home, "gems", "wf-#{version}")
      File.write(File.join(gem_dir, "BUILD"), "#{@build} #{Time.now.utc.iso8601}\n")
      write_shim(gem_dir)
      report
    end

    private

    def gem_cmd = File.join(File.dirname(@ruby), "gem")

    def run!(*cmd, chdir:)
      # Nothing of a Bundler or Ruby environment around this reaches gem.
      env = ENV.keys.grep(/\A(BUNDLE|BUNDLER|RUBYGEMS)_/).to_h { |k| [k, nil] }
               .merge("GEM_HOME" => gem_home, "GEM_PATH" => gem_home, "RUBYOPT" => nil, "RUBYLIB" => nil)
      out, err, st = Open3.capture3(env, *cmd, chdir: chdir)
      raise Failed, "#{cmd.join(" ")} failed:\n#{out}#{err}" unless st.success?
      out
    end

    def install_gem
      Dir.mktmpdir("wf-install") do |tmp|
        FileUtils.cp(@gem, File.join(tmp, "wf.gem"))
        args = %w[install --no-document --install-dir] + [gem_home]
        if @local
          # Every cached .gem beside wf's, so --local resolves its dependencies.
          @caches.each { |c| Dir.glob(File.join(c, "*.gem")).each { |g| FileUtils.cp(g, tmp) } }
          args << "--local"
        end
        FileUtils.rm_rf(gem_home)
        # gem by way of ruby: its shebang may name a Ruby that is not on PATH.
        run!(@ruby, gem_cmd, *args, File.join(tmp, "wf.gem"), chdir: tmp)
      end
    end

    def write_shim(gem_dir)
      bin = File.dirname(shim)
      FileUtils.mkdir_p(bin)
      vars = Wf::SHIM_VARS.join(" ")
      File.write("#{shim}.tmp", <<~SH)
        #!/bin/sh
        # wf #{version} (#{@build}), installed from #{@from}.
        # Runs wf with its own Ruby and gems, whatever the project around it pins.
        # What it overrides is saved, and wf puts it back once loaded, so the
        # scripts wf runs get the project's Ruby environment, not wf's.
        for v in #{vars}; do
          eval "[ \\"\\${$v+set}\\" = set ] && export WF_OUTER_$v=\\"\\$$v\\""
        done
        export WF_SHIM_VARS="#{vars}"
        unset RUBYOPT RUBYLIB BUNDLE_GEMFILE BUNDLE_BIN_PATH BUNDLER_SETUP BUNDLER_VERSION RUBYGEMS_GEMDEPS
        export GEM_HOME=#{gem_home}
        export GEM_PATH=#{gem_home}
        # Agents and scripts find this wf first on their PATH.
        export WF_BIN_DIR=#{bin}
        exec #{@ruby} #{File.join(gem_dir, "exe", "wf")} "$@"
      SH
      File.chmod(0o755, "#{shim}.tmp")
      File.rename("#{shim}.tmp", shim)
      return unless @link_dir

      FileUtils.mkdir_p(@link_dir)
      FileUtils.rm_f(link)
      File.symlink(shim, link)
    end

    def report
      lines = ["installed wf #{version} (#{@build}) at #{link}", "  ruby #{@ruby}", "  gems #{gem_home}"]
      return lines unless @link_dir

      on_path = ENV["PATH"].to_s.split(File::PATH_SEPARATOR).map { |d| File.expand_path(d) }.include?(@link_dir)
      lines << "  #{@link_dir} is not on your PATH; add it" unless on_path
      lines
    end
  end
end
