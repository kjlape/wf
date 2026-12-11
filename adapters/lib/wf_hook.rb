# frozen_string_literal: true

require "json"
require "open3"

# The helper every wf hook adapter shares (adapters/PROTOCOL.md). An adapter
# is a Ruby script that ends with
#
#   require_relative "../lib/wf_hook"
#   WfHook.run(
#     "forward" => ->(req) { { "ref" => ..., "url" => ... } },
#     "poll" => ->(req) { { "signals" => [...] } },
#     "close" => ->(req) { {} }
#   )
#
# An adapter that speaks version 2 says so, with protocols: [1, 2] after its
# handlers, and has an "add" handler too.
#
# It needs only Ruby's standard library; it does not require wf. Text in and
# out is UTF-8 whatever the locale: a service manager may set none.
module WfHook
  # The verbs of each version of the protocol.
  VERBS = { 1 => %w[forward poll close], 2 => %w[forward poll close add] }.freeze

  # The longest one command-line argument may be, in bytes (Linux's
  # MAX_ARG_STRLEN, less its NUL): text given to a CLI must fit.
  ARG_BYTES = (128 * 1024) - 1

  class Error < StandardError; end

  # Reads one request from stdin, answers it with the handler for its verb
  # and exits: 0 with the handler's result (or with {error} for a protocol or
  # verb this adapter does not speak), 1 with {error} when anything raised.
  # protocols: the versions it speaks. more: handlers given without braces,
  # which Ruby reads as keywords.
  def self.run(handlers = {}, protocols: [1], **more)
    Encoding.default_external = Encoding::UTF_8
    [$stdin, $stdout, $stderr].each { |io| io.set_encoding(Encoding::UTF_8) }
    exit call(handlers.merge(more), $stdin, $stdout, $stderr, protocols: protocols)
  end

  # run's work, returning the exit status. handlers: verb => callable that
  # takes the request (a Hash with string keys) and returns a Hash.
  def self.call(handlers, input, out, err, protocols: [1])
    request = parse(input.read)
    protocol = request["protocol"]
    unless protocols.include?(protocol)
      return answer(out, { "error" => "unknown protocol #{protocol.inspect} (this adapter speaks #{protocols.join(", ")})" })
    end

    verb = request["verb"]
    known = handlers.slice(*VERBS.fetch(protocol))
    handler = known[verb] or
      return answer(out, { "error" => %(unknown verb #{verb.to_s.inspect} (this adapter knows #{known.keys.join(", ")})) })

    result = handler.call(request)
    raise Error, "#{verb} returned #{result.class}, not a JSON object" unless result.is_a?(Hash)

    answer(out, result)
  rescue StandardError => e
    message = utf8(e.message).lines.first.to_s.strip
    err.puts message
    answer(out, { "error" => message }, status: 1)
  end

  def self.parse(text)
    request = JSON.parse(text)
    raise Error, "request is not a JSON object" unless request.is_a?(Hash)

    request
  rescue JSON::ParserError => e
    raise Error, "request is not JSON: #{utf8(e.message).lines.first.to_s.strip}"
  end

  def self.answer(out, result, status: 0)
    out.puts JSON.generate(result)
    out.flush
    status
  end

  # Runs a command (no shell) and returns its stdout; input goes to its stdin.
  # Raises Error "<command>: exit <n>: <stderr's last line>" when it fails, so
  # an adapter's {error} says what the service's CLI said. reason: for a CLI
  # that says why on stdout, a callable given it; nil from it means stderr.
  def self.sh(*argv, input: nil, reason: nil)
    out, err, status = Open3.capture3(*argv, stdin_data: input.to_s)
    return utf8(out) if status.success?

    last = reason&.call(utf8(out)) || utf8(err).lines.map(&:strip).reject(&:empty?).last
    raise Error, ["#{argv.first}: exit #{status.exitstatus}", last].compact.join(": ")
  rescue Errno::ENOENT
    raise Error, "#{argv.first}: not found"
  end

  # What a command printed, parsed: an Error naming the command when it is not JSON.
  def self.json(text, command)
    JSON.parse(text)
  rescue JSON::ParserError
    raise Error, "#{command}: not JSON: #{clip(text.lines.first.to_s.strip, chars: 80)}"
  end

  # poll's result: the signals the block returns for each item. An item whose
  # block raises Error is in errors by its key, the others reported all the
  # same; or in gone, when the block given as gone says it was deleted.
  def self.collect(items, gone:)
    result = { "signals" => [], "gone" => [], "errors" => {} }
    items.to_a.each do |item|
      result["signals"].concat(yield(item))
    rescue Error => e
      gone.call(item) ? result["gone"] << item["key"] : result["errors"][item["key"]] = "#{item["ref"]}: #{e.message}"
    end
    result.reject { |field, value| field != "signals" && value.empty? }
  end

  # text's last non-blank line, stripped. A marker counts only there, where the
  # adapter puts its own: text wf quotes (a question, a label) may hold one.
  def self.last_line(text) = text.to_s.lines.map(&:strip).reject(&:empty?).last.to_s

  # text in at most so many characters and bytes, ending in … when cut.
  def self.clip(text, chars: text.length, bytes: ARG_BYTES)
    return text if text.length <= chars && text.bytesize <= bytes

    "#{text[0, chars - 1].byteslice(0, bytes - "…".bytesize).scrub("").rstrip}…"
  end

  # text's bytes read as UTF-8, any that are not replaced.
  def self.utf8(text) = text.dup.force_encoding(Encoding::UTF_8).scrub
end
