# frozen_string_literal: true

require_relative "store"
require_relative "trust"
require_relative "projection"
require_relative "render"
require_relative "clock"

module Wf
  # The agent's write path: `wf post` and its aliases `wf done` / `wf blocked`.
  # Validates a request and appends one agent-authored event. Rejections
  # record nothing. The author is stamped from env; the caller never supplies
  # author, step or round.
  class WritePath
    ENV_CONTRACT = %w[WF_STATE_DIR WF_RUN WF_ROLE WF_STEP].freeze
    TYPES = %w[step.reported].freeze
    FIELDS = %w[exit].freeze

    OK = 0
    ENV_MISSING = 64
    NOT_ALLOWED = 65
    BAD_SHAPE = 66
    BAD_STATE = 67
    STORE_FAILED = 68

    Rejected = Class.new(StandardError) do
      attr_reader :code

      def initialize(code, message)
        @code = code
        super(message)
      end
    end

    def initialize(env:, trust:, clock: Clock.new)
      @env = env
      @trust = trust
      @clock = clock
    end

    # argv: [type, key=value..., text words...]. Returns the exit code.
    def call(argv, stdin: nil, out: $stdout, err: $stderr)
      event = post(argv, stdin)
      out.puts event["id"]
      OK
    rescue Rejected => e
      err.puts e.message
      e.code
    end

    private

    def post(argv, stdin)
      missing = ENV_CONTRACT.select { |k| @env[k].to_s.empty? }
      unless missing.empty?
        reject ENV_MISSING, "wf: this command is for an agent inside a wf run; missing #{missing.join(", ")}.",
               "wf: nothing was recorded."
      end

      run = @env["WF_RUN"]
      role = @env["WF_ROLE"]
      step_name = @env["WF_STEP"]
      type, *rest = argv
      fields, words = split_fields(rest)

      store = Store.new(@env["WF_STATE_DIR"], clock: @clock)
      events, definition = load_run(store, run)
      state = Projection.fold(events, definition)
      workflow = definition.workflow(state.workflow)
      step = workflow&.step(step_name) || workflow&.step(state.step)

      unless TYPES.include?(type)
        reject NOT_ALLOWED, "wf: event type #{type.inspect} cannot be posted. Allowed: #{TYPES.join(", ")}.",
               finish_hint(step)
      end
      if fields.key?("exit") && step && !step.exits.include?(fields["exit"])
        reject NOT_ALLOWED, "wf: exit \"#{fields["exit"]}\" is not allowed in step \"#{step.name}\". " \
                            "Allowed: #{step.exits.join(", ")}.", finish_hint(step)
      end

      unknown = fields.keys - FIELDS
      reject BAD_SHAPE, "wf: unknown field#{"s" if unknown.size > 1} #{unknown.join(", ")}.", finish_hint(step) if unknown.any?
      reject BAD_SHAPE, "wf: missing field exit (wf post step.reported exit=<exit> \"<text>\").", finish_hint(step) unless fields.key?("exit")

      text = words.empty? ? read_stdin(stdin) : words.join(" ")
      reject BAD_SHAPE, "wf: the result text is empty.", finish_hint(step) if text.strip.empty?
      if text.bytesize > Store::BLOB_CAP
        reject BAD_SHAPE, "wf: the result text is #{text.bytesize} bytes; the limit is #{Store::BLOB_CAP}.",
               "wf: nothing was recorded. Shorten it and run the command again."
      end

      payload = { "step" => step_name, "exit" => fields["exit"] }
      reject BAD_STATE, "wf: the run is not live (no runner holds #{store.lock_path}).", "wf: nothing was recorded. Do not retry." unless store.live?

      candidate = { "seq" => (events.last&.fetch("seq") || 0) + 1, "run" => run, "type" => type,
                    "author" => "agent:#{run}/#{role}", "payload" => payload.merge("text_ref" => "") }
      if (why = Projection.report_rejection(state, candidate, definition))
        reject BAD_STATE, "wf: #{why}.", "wf: nothing was recorded. Do not retry."
      end

      begin
        text_ref = store.put_blob(text)
        store.append(run, type: type, author: candidate["author"], payload: payload.merge("text_ref" => text_ref))
      rescue Store::Error => e
        reject STORE_FAILED, "wf: could not record the result: #{e.message}", "wf: run the same command again."
      end
    end

    def load_run(store, run)
      events = store.events(run)
      reject BAD_STATE, "wf: run #{run} has no events in #{store.root}.", "wf: nothing was recorded. Do not retry." if events.empty?

      [events, Loader.load_bound(store, events, trust: @trust)]
    rescue Store::Error => e
      reject STORE_FAILED, "wf: cannot read run #{run}: #{e.message}", "wf: nothing was recorded."
    rescue Loader::Untrusted, DSL::Error => e
      reject BAD_STATE, "wf: the run's workflow cannot be loaded: #{e.message}", "wf: nothing was recorded. Do not retry."
    end

    # Leading key=value words are fields; the rest is the text.
    def split_fields(words)
      fields = {}
      words = words.dup
      while (w = words.first) && (m = w.match(/\A([a-z_]+)=(.*)\z/m))
        fields[m[1]] = m[2]
        words.shift
      end
      [fields, words]
    end

    def read_stdin(stdin)
      return "" if stdin.nil? || (stdin.respond_to?(:tty?) && stdin.tty?)

      stdin.read.to_s
    end

    def finish_hint(step)
      cmds = (step&.exits || [DONE, BLOCKED]).map { |x| Render.command(x) }
      "wf: nothing was recorded. Run one of: #{cmds.join("  |  ")}"
    end

    def reject(code, *lines)
      raise Rejected.new(code, lines.join("\n"))
    end
  end
end
