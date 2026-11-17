# frozen_string_literal: true

require_relative "store"
require_relative "owner_key"
require_relative "signatures"
require_relative "write_path"
require_relative "clock"

module Wf
  # `wf answer [--run <id>] <exit> [text]`: the owner's write path. Signs and
  # appends one owner-authored step.reported for the run's open human step.
  # Exit codes are the agent write path's; rejections record nothing.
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

      store = Store.new(Store.default_root(@env, @cwd), clock: @clock)
      run ||= store.latest_run
      reject WritePath::BAD_STATE, "wf: no runs in #{store.root}." unless run
      events = begin
        store.events(run)
      rescue Store::Error => e
        reject WritePath::STORE_FAILED, "wf: cannot read run #{run}: #{e.message}"
      end
      reject WritePath::BAD_STATE, "wf: no run #{run} in #{store.root}." if events.empty?

      state = Signatures.project(events)
      bound = state.principals[Projection::OWNER]
      unless state.running? && state.turn_open && state.turn_role == Projection::OWNER && bound && !state.report
        reject WritePath::BAD_STATE, "wf: no owner step is waiting for an answer in run #{run}#{" (it is #{state.state})" unless state.running?}."
      end
      unless key.key_id == bound
        reject WritePath::NOT_ALLOWED, "wf: your owner key #{key.key_id} is not the key bound to run #{run} (#{bound})."
      end
      unless state.exits.include?(exit_name)
        reject WritePath::NOT_ALLOWED, "wf: exit \"#{exit_name}\" is not allowed in step \"#{state.step}\". " \
                                       "Allowed: #{state.exits.join(", ")}."
      end

      text = words.empty? ? read_stdin(stdin) : words.join(" ")
      if text.bytesize > Store::BLOB_CAP
        reject WritePath::BAD_SHAPE, "wf: the answer is #{text.bytesize} bytes; the limit is #{Store::BLOB_CAP}."
      end
      reject WritePath::BAD_STATE, "wf: the run is not live (no runner holds #{store.lock_path})." unless store.live?

      payload = { "step" => state.step, "exit" => exit_name }
      if (why = Projection.report_rejection(state, { "author" => Projection::OWNER, "payload" => payload }))
        reject WritePath::BAD_STATE, "wf: #{why}."
      end

      begin
        store.append(run, type: "step.reported", author: Projection::OWNER,
                          payload: payload.merge("text_ref" => store.put_blob(text)), signer: key)
      rescue Store::Error => e
        reject WritePath::STORE_FAILED, "wf: could not record the answer: #{e.message}", "wf: run the same command again."
      end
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
