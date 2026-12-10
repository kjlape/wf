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
# It needs only Ruby's standard library; it does not require wf.
module WfHook
  PROTOCOL = 1
  VERBS = %w[forward poll close].freeze

  class Error < StandardError; end

  # Reads one request from stdin, answers it with the handler for its verb
  # and exits: 0 with the handler's result (or with {error} for a protocol or
  # verb this adapter does not speak), 1 with {error} when anything raised.
  def self.run(handlers)
    exit call(handlers, $stdin, $stdout, $stderr)
  end

  # run's work, returning the exit status. handlers: verb => callable that
  # takes the request (a Hash with string keys) and returns a Hash.
  def self.call(handlers, input, out, err)
    request = parse(input.read)
    if request["protocol"] != PROTOCOL
      return answer(out, { "error" => "unknown protocol #{request["protocol"].inspect} (this adapter speaks #{PROTOCOL})" })
    end

    verb = request["verb"]
    handler = handlers[verb] if VERBS.include?(verb)
    unless handler
      return answer(out, { "error" => %(unknown verb #{verb.to_s.inspect} (this adapter knows #{handlers.keys.join(", ")})) })
    end

    result = handler.call(request)
    raise Error, "#{verb} returned #{result.class}, not a JSON object" unless result.is_a?(Hash)

    answer(out, result)
  rescue StandardError => e
    message = e.message.lines.first.to_s.strip
    err.puts message
    answer(out, { "error" => message }, status: 1)
  end

  def self.parse(text)
    request = JSON.parse(text)
    raise Error, "request is not a JSON object" unless request.is_a?(Hash)

    request
  rescue JSON::ParserError => e
    raise Error, "request is not JSON: #{e.message.lines.first.to_s.strip}"
  end

  def self.answer(out, result, status: 0)
    out.puts JSON.generate(result)
    out.flush
    status
  end

  # Runs a command (no shell) and returns its stdout; input goes to its stdin.
  # Raises Error "<command>: exit <n>: <stderr's last line>" when it fails, so
  # an adapter's {error} says what the service's CLI said.
  def self.sh(*argv, input: nil)
    out, err, status = Open3.capture3(*argv, stdin_data: input.to_s)
    return out if status.success?

    last = err.lines.map(&:strip).reject(&:empty?).last
    raise Error, ["#{argv.first}: exit #{status.exitstatus}", last].compact.join(": ")
  rescue Errno::ENOENT
    raise Error, "#{argv.first}: not found"
  end
end
