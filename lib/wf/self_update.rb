# frozen_string_literal: true

require "digest"
require "openssl"
require "rubygems/package"
require "tmpdir"

module Wf
  # `wf self-update [--to <version>]`: fetches a release's wf.gem from a
  # releases page laid out as GitHub's (latest/download/wf.gem, or
  # download/v<version>/wf.gem, each beside its wf.gem.sha256), checks it,
  # and installs it beside the running wf. Older versions stay installed, so
  # --to an older one is how to go back.
  class SelfUpdate
    Error = Class.new(StandardError)

    RELEASES = "https://github.com/kjlape/wf/releases"
    REDIRECTS = 5

    # The running wf, if bin/install or bin/install-gem put it there: its
    # gem is at <prefix>/versions/<v>-<build>/gems/wf-<v>.
    def self.for_running(env)
      root = Wf::ROOT
      build_file = File.join(root, "BUILD")
      installed = File.file?(build_file)
      build = installed ? File.read(build_file).split.first : nil
      gem_home = File.expand_path("../..", root)
      prefix = File.expand_path("../..", gem_home)
      install = lambda do |gem:, local:|
        Install.new(gem: gem, build: "release", prefix: prefix, local: local,
                    caches: [File.join(gem_home, "cache")]).call
      end
      base = env["WF_RELEASES"].to_s.empty? ? RELEASES : env["WF_RELEASES"]
      new(base: base, current: VERSION, installed: installed, build: build, install: install)
    end

    # build: the label the running wf was installed with (BUILD).
    def initialize(base:, current:, installed:, install:, build: nil, fetch: method(:fetch))
      @base = base.chomp("/")
      @current = Gem::Version.new(current)
      @installed = installed
      @build = build
      @install = install
      @fetch = fetch
    end

    # Returns what to tell the owner, one line each.
    def call(to: nil)
      raise Error, "wf: this wf runs from a checkout (#{Wf::ROOT}); update it with git pull and bin/install" unless @installed
      raise Error, "wf: this wf was installed by Homebrew; update it with brew upgrade wf" if @build == "homebrew"

      url = to ? "#{@base}/download/v#{to}/wf.gem" : "#{@base}/latest/download/wf.gem"
      bytes = @fetch.call(url)
      sum = @fetch.call("#{url}.sha256").split.first.to_s
      raise Error, "wf: #{url} does not match its sha256 (#{url}.sha256); nothing installed" unless Digest::SHA256.hexdigest(bytes) == sum

      Dir.mktmpdir("wf-self-update") do |tmp|
        gem = File.join(tmp, "wf.gem")
        File.binwrite(gem, bytes)
        spec = Gem::Package.new(gem).spec
        raise Error, "wf: #{url} is #{spec.name} #{spec.version}, not wf" unless spec.name == "wf"

        skip = skip_reason(spec.version, to)
        next [skip] if skip

        install(gem) + ["  was wf #{@current}"]
      end
    rescue Gem::Package::Error => e
      raise Error, "wf: #{url} is not a gem: #{e.message}"
    end

    private

    def skip_reason(version, to)
      if version == @current
        to ? "wf #{version} is already installed; nothing to do" : "wf #{version} is the latest release; nothing to do"
      elsif !to && version < @current
        "wf #{@current} is newer than the latest release (#{version}); nothing to do"
      end
    end

    # Offline first, from the running wf's own gem cache; rubygems.org only
    # when that cannot resolve (a release with a new dependency).
    def install(gem)
      @install.call(gem: gem, local: true)
    rescue Install::Failed
      @install.call(gem: gem, local: false)
    end

    def fetch(url, redirects = REDIRECTS)
      require "net/http" # here: its load is a third of wf's, for this one command
      uri = URI(url)
      return File.binread(uri.path) if uri.scheme == "file"
      raise Error, "wf: #{url}: only https and file releases" unless %w[https http].include?(uri.scheme)

      res = Net::HTTP.get_response(uri)
      case res
      when Net::HTTPSuccess then res.body
      when Net::HTTPRedirection
        raise Error, "wf: #{url}: too many redirects" if redirects.zero?

        fetch(URI.join(url, res["location"]).to_s, redirects - 1)
      else raise Error, "wf: #{url}: #{res.code} #{res.message}"
      end
    rescue Errno::ENOENT
      raise Error, "wf: #{url}: no such file"
    rescue SocketError, SystemCallError, Net::OpenTimeout, Net::ReadTimeout, OpenSSL::SSL::SSLError => e
      raise Error, "wf: #{url}: #{e.message}"
    end
  end
end
