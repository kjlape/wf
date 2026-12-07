# frozen_string_literal: true

require_relative "store"
require_relative "stores"
require_relative "owner_key"
require_relative "write_path"
require_relative "actions/reply"
require_relative "clock"

module Wf
  # `wf reply [--run <id>] [--pick <n|label>] <text>`: the owner answers an
  # agent's open question, or picks one of its options with an optional
  # note (cycle structured-questions 02; --run and --pick in either order). Parsing, the WF_ROLE refusal, key loading and output live here;
  # Actions::Reply does the rest. Without --run it answers the one open
  # question bound to this owner's key.
  class Reply
    def initialize(env:, cwd:, clock: Clock.new)
      @env = env
      @cwd = cwd
      @clock = clock
    end

    def call(argv, stdin: nil, out: $stdout, err: $stderr)
      out.puts reply(argv.dup, stdin)["id"]
      WritePath::OK
    rescue WritePath::Rejected => e
      err.puts e.message
      e.code
    end

    private

    def reply(argv, stdin)
      reject WritePath::ENV_MISSING, "wf: wf reply is for the owner, not an agent (WF_ROLE is set)." if @env["WF_ROLE"].to_s != ""
      run = pick = nil
      while %w[--run --pick].include?(argv.first)
        if argv.shift == "--run"
          run = argv.shift
          reject WritePath::ENV_MISSING, Actions::Reply::USAGE if run.to_s.empty?
        else
          pick = argv.shift
          reject WritePath::BAD_SHAPE, "wf: --pick needs an option's number or label." if pick.to_s.strip.empty?
        end
      end

      key = begin
        OwnerKey.load(OwnerKey.dir(@env))
      rescue OwnerKey::Error => e
        reject WritePath::ENV_MISSING, e.message
      end
      reject WritePath::ENV_MISSING, "wf: there is no owner key in #{OwnerKey.dir(@env)}. Run: wf owner init" unless key

      text = argv.empty? ? read_stdin(stdin) : argv.join(" ")
      store, run = locate(run)
      result = Actions::Reply.call(store: store, run: run, text: text, key: key, pick: pick)
      raise WritePath::Rejected.new(result.code, result.message) if result.is_a?(Actions::Reply::Rejected)

      result.event
    end

    # The store a --run id (maybe <run>@<project>) lives in, and its id there.
    def locate(run)
      Stores.locate(Project.resolve(cwd: @cwd, env: @env), run, env: @env, clock: @clock)
    rescue Store::Error => e
      reject WritePath::BAD_STATE, e.message
    end

    def read_stdin(stdin)
      return "" if stdin.nil? || (stdin.respond_to?(:tty?) && stdin.tty?)

      stdin.read.to_s
    end

    def reject(code, *lines)
      lines << "wf: nothing was recorded." if lines.size == 1
      raise WritePath::Rejected.new(code, lines.join("\n"))
    end
  end
end
