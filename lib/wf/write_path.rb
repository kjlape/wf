# frozen_string_literal: true

require_relative "store"
require_relative "projection"
require_relative "render"
require_relative "clock"

module Wf
  # The agent's write path: `wf post` and its aliases `wf done` / `wf blocked`.
  # Validates a request and appends one agent-authored event. Rejections
  # record nothing. The author is stamped from env; the caller never supplies
  # author, step or round. Everything it checks comes from the run's log.
  class WritePath
    ENV_CONTRACT = %w[WF_STATE_DIR WF_RUN WF_ROLE].freeze
    TYPES = %w[step.reported].freeze
    FIELDS = %w[exit].freeze

    OK = 0
    ENV_MISSING = 64
    NOT_ALLOWED = 65
    BAD_SHAPE = 66
    BAD_STATE = 67
    STORE_FAILED = 68

    # `wf ask --option` (cycle structured-questions 01).
    MAX_OPTIONS = 4
    LABEL_CAP = 40
    OTHER = "other"

    Rejected = Class.new(StandardError) do
      attr_reader :code

      def initialize(code, message)
        @code = code
        super(message)
      end
    end
    # What an answer or a reply was for is over: the owner's step, or the
    # question, waits for it no longer.
    Stale = Class.new(Rejected)

    def initialize(env:, clock: Clock.new)
      @env = env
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

    # `wf ask [--option "<label>[: <description>]"]... [text]`, the flags
    # anywhere and `--` ending them: one agent-authored question.asked for
    # the open turn, returning at once (cycle ask-the-owner 01; options,
    # cycle structured-questions 01).
    # Returns the exit code.
    def ask(words, stdin: nil, out: $stdout, err: $stderr)
      out.puts record_question(words, stdin)["id"]
      OK
    rescue Rejected => e
      err.puts e.message
      e.code
    end

    private

    def record_question(argv, stdin)
      # A script step has the contract but no WF_ROLE (decision D).
      if @env["WF_ROLE"].to_s.empty? && !@env["WF_RUN"].to_s.empty? && !@env["WF_STATE_DIR"].to_s.empty?
        reject ENV_MISSING, "wf: wf ask is for an agent; a script reports through its exit code " \
                            "(exit 2 to escalate to the owner).", "wf: nothing was recorded."
      end
      check_env!
      run = @env["WF_RUN"]
      store = Store.new(@env["WF_STATE_DIR"], clock: @clock)
      events = load_run(store, run)
      state = Signatures.project(events)
      unless state.principals.key?(Projection::OWNER)
        reject NOT_ALLOWED, "wf: this run has no owner to ask; if you cannot go on, run #{Render.command(BLOCKED)}",
               "wf: nothing was recorded."
      end

      options, words = split_options(argv)
      text = words.empty? ? read_stdin(stdin) : words.join(" ")
      reject BAD_SHAPE, "wf: the question is empty.", "wf: nothing was recorded." if text.strip.empty?
      if text.bytesize > Store::BLOB_CAP
        reject BAD_SHAPE, "wf: the question is #{text.bytesize} bytes; the limit is #{Store::BLOB_CAP}.",
               "wf: nothing was recorded. Shorten it and run the command again."
      end
      check_options!(options)
      if (why = store.not_live_reason(run))
        reject BAD_STATE, "wf: #{why}.", "wf: nothing was recorded. Do not retry."
      end
      if Projection.open_question?(state)
        q = state.question
        reject BAD_STATE, "wf: this run already has an open question (asked at ##{q[:seq]}); wait for the answer",
               "wf: nothing was recorded."
      end

      type = "question.asked"
      author = "agent:#{run}/#{@env["WF_ROLE"]}"
      payload = { "step" => state.step, "turn" => state.turn }
      payload["options"] = options unless options.empty?
      candidate = { "run" => run, "type" => type, "author" => author, "payload" => payload }
      if (why = Projection.question_rejection(state, candidate))
        reject BAD_STATE, "wf: #{why}.", "wf: nothing was recorded. Do not retry."
      end

      begin
        store.append(run, type: type, author: author, payload: payload.merge("text_ref" => store.put_blob(text)))
      rescue Store::Error => e
        reject STORE_FAILED, "wf: could not record the question: #{e.message}", "wf: run the same command again."
      end
    end

    # `--option <spec>` pairs anywhere in argv are the options,
    # [{label, description}]; the other words, in order, are the question.
    # `--` ends the flags: every word after it is the question's. A spec's
    # label is the text before its first ": ", its description (or nil) the
    # rest, both stripped.
    def split_options(argv)
      words = argv.dup
      options = []
      question = []
      while (word = words.shift)
        case word
        when "--" then break question.concat(words)
        when "--option"
          spec = words.shift or reject BAD_SHAPE, 'wf: --option needs "<label>[: <description>]".', "wf: nothing was recorded."
          label, description = spec.split(": ", 2).map(&:strip)
          options << { "label" => label.to_s, "description" => (description unless description.to_s.empty?) }
        else question << word
        end
      end
      [options, question]
    end

    def check_options!(options)
      return if options.empty?

      bad = ->(why) { reject BAD_SHAPE, "wf: #{why}.", "wf: nothing was recorded." }
      bad.("one option; offer 2 to 4, or none") if options.size == 1
      bad.("#{options.size} options; offer at most #{MAX_OPTIONS}") if options.size > MAX_OPTIONS
      options.each.with_index(1) do |o, n|
        label = o["label"]
        bad.("option #{n} has a newline; keep a label and its description on one line") if "#{label}#{o["description"]}".include?("\n")
        bad.("option #{n} has an empty label") if label.empty?
        bad.("option #{n}'s label is #{label.length} characters; the limit is #{LABEL_CAP}") if label.length > LABEL_CAP
        bad.("option #{n}'s label #{label.inspect} is only digits; wf reply --pick takes a number as the option's place") if label.match?(/\A\d+\z/)
        bad.("option #{n} is labelled #{label.inspect}; #{OTHER} is reserved for answering outside the options") if label.casecmp?(OTHER)
        size = o["description"].to_s.bytesize
        bad.("option #{n}'s description is #{size} bytes; the limit is #{Store::INLINE_CAP}") if size > Store::INLINE_CAP
      end
      labels = options.map { |o| o["label"].downcase }
      labels.each_with_index do |label, i|
        first = labels.index(label)
        bad.("options #{first + 1} and #{i + 1} have the same label (#{label})") if first < i
      end
    end

    def check_env!
      missing = ENV_CONTRACT.select { |k| @env[k].to_s.empty? }
      return if missing.empty?

      reject ENV_MISSING, "wf: this command is for an agent inside a wf run; missing #{missing.join(", ")}.",
             "wf: nothing was recorded."
    end

    def post(argv, stdin)
      check_env!

      run = @env["WF_RUN"]
      role = @env["WF_ROLE"]
      type, *rest = argv
      fields, words = split_fields(rest)

      store = Store.new(@env["WF_STATE_DIR"], clock: @clock)
      events = load_run(store, run)
      state = Signatures.project(events)
      # A post is always for the step the run is in now.
      step_name = state.step
      exits = state.exits

      unless TYPES.include?(type)
        reject NOT_ALLOWED, "wf: event type #{type.inspect} cannot be posted. Allowed: #{TYPES.join(", ")}.",
               finish_hint(exits)
      end
      if fields.key?("exit") && !exits.include?(fields["exit"])
        reject NOT_ALLOWED, "wf: exit \"#{fields["exit"]}\" is not allowed in step \"#{step_name}\". " \
                            "Allowed: #{exits.join(", ")}.", finish_hint(exits)
      end

      unknown = fields.keys - FIELDS
      reject BAD_SHAPE, "wf: unknown field#{"s" if unknown.size > 1} #{unknown.join(", ")}.", finish_hint(exits) if unknown.any?
      reject BAD_SHAPE, "wf: missing field exit (wf post step.reported exit=<exit> \"<text>\").", finish_hint(exits) unless fields.key?("exit")

      text = words.empty? ? read_stdin(stdin) : words.join(" ")
      reject BAD_SHAPE, "wf: the result text is empty.", finish_hint(exits) if text.strip.empty?
      if text.bytesize > Store::BLOB_CAP
        reject BAD_SHAPE, "wf: the result text is #{text.bytesize} bytes; the limit is #{Store::BLOB_CAP}.",
               "wf: nothing was recorded. Shorten it and run the command again."
      end

      payload = { "step" => step_name, "exit" => fields["exit"] }
      if (why = store.not_live_reason(run))
        reject BAD_STATE, "wf: #{why}.", "wf: nothing was recorded. Do not retry."
      end

      candidate = { "seq" => (events.last&.fetch("seq") || 0) + 1, "run" => run, "type" => type,
                    "author" => "agent:#{run}/#{role}", "payload" => payload.merge("text_ref" => "") }
      if (why = Projection.report_rejection(state, candidate))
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

      events
    rescue Store::Error => e
      reject STORE_FAILED, "wf: cannot read run #{run}: #{e.message}", "wf: nothing was recorded."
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

    def finish_hint(exits)
      cmds = exits.map { |x| Render.command(x) }
      "wf: nothing was recorded. Run one of: #{cmds.join("  |  ")}"
    end

    def reject(code, *lines)
      raise Rejected.new(code, lines.join("\n"))
    end
  end
end
