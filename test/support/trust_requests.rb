# frozen_string_literal: true

require "socket"

# For tests of what's said on a trust request (Hooks::Kinds::Trust): passes of
# a hook, with the adapter and the daemon's end of its socket stood in for.
module TrustRequests
  include WfTestHelpers

  OTHER = "#{HELLO}# another version\n".freeze
  POSTS = { "item" => "f-item", "react" => "f-react" }.freeze

  # A daemon as its clients see one. asked: each start it was asked for;
  # answers: a request's text => what it answers instead of starting it.
  class Daemon
    attr_reader :asked, :answers

    def initialize(env)
      @paths = Wf::Daemon::Paths.new(env).prepare!
      @lock = File.open(@paths.lock, File::RDWR | File::CREAT).tap { |f| f.flock(File::LOCK_EX) }
      @server = UNIXServer.new(@paths.socket)
      @asked = Queue.new
      @answers = {}
      @thread = Thread.new { loop { Thread.new(@server.accept) { |sock| serve(sock) } } }
    end

    def stop
      @thread.kill.join
      @server.close
      FileUtils.rm_f(@paths.socket)
      @lock.close
    end

    def starts = Array.new(@asked.size) { @asked.pop }

    private

    def serve(sock)
      request = JSON.parse(sock.gets)
      sock.puts JSON.generate(request["op"] == "start_waiting" ? start(request) : { "ok" => true })
      sock.close
    end

    def start(request)
      @asked << request
      @answers[request["request"]] || { "ok" => true, "run" => "r-#{request["request"].tr(" ", "-")}" }
    end
  end

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wfh")) # short: a socket's path may have 107 bytes
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"), "HOME" => @tmp,
             "PATH" => ENV.fetch("PATH"), "LC_ALL" => "C.UTF-8" }
    @key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(@env))
    @clock = Wf::FakeClock.new(Time.utc(2026, 12, 11, 9, 0, 0))
    @code = Wf::Bundle.new("workflow.rb" => HELLO)
    @posts = Hash.new { |all, key| all[key] = POSTS.dup } # what wf's posts on an item say now
    @signals = []
    @answers = {}
    @daemon = Daemon.new(@env)
  end

  def teardown
    @daemon&.stop
    FileUtils.rm_rf(@tmp)
  end

  def daemon_down = @daemon = @daemon.stop && nil
  def waiting = Wf::Waiting.new(@env, clock: @clock)
  def trust = Wf::Trust.from_env(@env)
  def trusted?(code = @code) = trust.trusted?(code.digest)
  def request(project = "acme/storefront") = waiting.requests.find { |r| r["project"] == project }
  def states = waiting.requests.flat_map { |r| r["runs"] }.to_h { |run| [run["request"], run["state"]] }
  def key(project = "acme/storefront") = "#{request(project)["id"]}@#{project}"
  def state(name = "github") = Wf::Hooks::State.read(name, @env)
  def ended = waiting.requests.map { |r| r["ended"] }
  def item(name = "github") = state(name).items[key]
  def minutes(n) = @clock.sleep(n * 60)

  def checkout(name, source = HELLO)
    dir = File.join(@tmp, name)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "workflow.rb"), source)
    dir
  end

  def refused(words, project: "acme/storefront", dir: checkout("storefront"), code: @code, **over)
    origin(dir, project) if File.directory?(dir)
    waiting.keep(root: File.join(@tmp, "roots", project), project: project, dir: dir, workflow: "fix", request: words,
                 inputs: {}, bundle: code, **over)
  end

  # One pass of a hook: what it closed items with, [[key's project, text]].
  # @sent: the items it sent. It raises what made the hook fail.
  def one_pass(name: "github", sends: %w[trust], kinds: Wf::Hooks::Kinds::ALL, whitelist: %w[octocat])
    closed = []
    @sent = []
    call = lambda do |_hook, verb, body, **|
      body = JSON.parse(JSON.generate(body))
      closed << [body.dig("item", "key").split("@").last, body["outcome"]["text"]] if verb == "close"
      @sent << body["item"] if verb == "forward"
      reply = @answers.fetch(verb) { answer(verb, body) }
      raise reply if reply.is_a?(Exception)

      JSON.parse(JSON.generate(reply))
    end
    hook = Wf::Hooks::Hook.new(name: name, adapter: "x", whitelist: whitelist, settings: {}, sends: sends)
    @pass = Wf::Hooks::Pass.new(hook, env: @env, clock: @clock, key: @key, call: call, kinds: kinds)
    @pass.run
    closed
  end

  # An adapter that does as it should.
  def answer(verb, body)
    case verb
    when "forward" then { ref: "ref", url: "https://example.invalid/1", posts: @posts[body["item"]["key"]], parts: 1 }
    when "add"
      added = { "added #{body["add"]["id"]}" => "f-added" }
      @posts[body["item"]["key"]].update(added)
      { posts: added, parts: 1 }
    when "poll" then { signals: @signals, posts: @posts.slice(*body["items"].map { |i| i["key"] }) }
    else {}
    end
  end

  # What's on an item from here on: its "React here", and reactions to it.
  def said(*reactions, key: self.key)
    react = { "key" => key, "kind" => "comment", "id" => "r", "author" => "wf-bot", "text" => "React here",
              "at" => "2026-12-11T09:00:00Z", "react" => true }
    @signals = [react, *reactions.map { |r| { "key" => key, **r } }]
  end

  def up(by: "octocat", minute: 1, on: "r")
    { "kind" => "thumbs_up", "comment_id" => on, "by" => by, "at" => format("2026-12-11T09:%02d:00Z", minute) }
  end

  def down(**) = up(**).merge("kind" => "thumbs_down")

  # A request that's out.
  def asked(words = "add a button", **)
    refused(words, **)
    assert_empty one_pass
  end

  def assert_nothing(state = "waiting", words = "add a button")
    refute trusted?, "it was trusted"
    assert_empty @daemon.starts if @daemon
    assert_equal state, states[words]
  end

  # The kind, made to do something just before or after the code is trusted.
  def kinds(before: -> {}, after: -> {})
    watched = Struct.new(:trust) do
      def trusted?(...) = trust.trusted?(...)
      def dir = trust.dir
    end
    kind = Class.new(Wf::Hooks::Kinds::Trust)
    kind.define_method(:trust) do
      watched.new(super()).tap do |t|
        t.define_singleton_method(:trust!) do |*args, **opts|
          before.call
          trust.trust!(*args, **opts).tap { after.call }
        end
      end
    end
    [kind]
  end
end
