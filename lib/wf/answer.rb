# frozen_string_literal: true

require_relative "store"
require_relative "stores"
require_relative "owner_key"
require_relative "write_path"
require_relative "actions/answer"
require_relative "clock"

module Wf
  # `wf answer [--run <id>] <exit> [text]`: the owner's write path. Signs and
  # appends one owner-authored step.reported for the run's open human step.
  # Exit codes are the agent write path's; rejections record nothing. Only
  # argument parsing, the WF_ROLE refusal, key loading and output live here;
  # Actions::Answer does the rest.
  class Answer
    USAGE = "usage: wf answer [--run <id>] <exit> [text]"

    def initialize(env:, cwd:, clock: Clock.new)
      @env = env
      @cwd = cwd
      @clock = clock
    end

    def call(argv, stdin: nil, out: $stdout, err: $stderr)
      out.puts answer(argv.dup, stdin)["id"]
      WritePath::OK
    rescue WritePath::Rejected => e
      err.puts e.message
      e.code
    end

    private

    def answer(argv, stdin)
      # A confused agent must not answer for its owner, even with the key at hand.
      reject WritePath::ENV_MISSING, "wf: wf answer is for the owner, not an agent (WF_ROLE is set)." if @env["WF_ROLE"].to_s != ""

      run = nil
      if argv.first == "--run"
        argv.shift
        run = argv.shift or reject(WritePath::ENV_MISSING, USAGE)
      end
      exit_name, *words = argv
      reject WritePath::ENV_MISSING, USAGE if exit_name.nil? || exit_name.empty?

      key = begin
        OwnerKey.load(OwnerKey.dir(@env))
      rescue OwnerKey::Error => e
        reject WritePath::ENV_MISSING, e.message
      end
      reject WritePath::ENV_MISSING, "wf: there is no owner key in #{OwnerKey.dir(@env)}. Run: wf owner init" unless key

      store, run = locate(run)
      text = words.empty? ? read_stdin(stdin) : words.join(" ")
      result = Actions::Answer.call(store: store, run: run, exit: exit_name, text: text, key: key)
      raise WritePath::Rejected.new(result.code, result.message) if result.is_a?(Actions::Answer::Rejected)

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
