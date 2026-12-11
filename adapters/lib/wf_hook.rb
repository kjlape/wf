# frozen_string_literal: true

require "digest"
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

  # Why a version 2 item isn't forwarded (after which of the service's it is)
  # when the one its key has isn't what's being sent.
  SAYS_ELSE = "is already there for this, but says something else"

  class Error < StandardError
    # The item ({"ref", "url"}) that a failed forward has left on the service,
    # unfinished, or nil. It goes out with the error.
    attr_accessor :item
  end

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
    answer(out, { "error" => message, **(e.item if e.is_a?(Error)).to_h }, status: 1)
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

  # An item's body (its {"text"} and {"literal"} blocks) as the text of each
  # post it takes: the item itself, then comments. All of it is there, or nil
  # when it would take more than max posts. The block renders one block for the
  # service, of no fewer characters when the block holds more; join goes
  # between two. chars and bytes are what one post may hold, less any marker
  # the adapter adds.
  def self.posts(body, chars:, bytes:, max: 10, join: "\n\n", &render)
    whole = body.map(&render).join(join)
    return [whole] if whole.length <= chars && whole.bytesize <= bytes

    Splitter.new(chars: chars, bytes: bytes, max: max, join: join, render: render).split(body)
  end

  # posts' work for a body that doesn't fit one: each post is filled in turn,
  # with room kept for the line that says it continues, or which part it is.
  class Splitter
    def initialize(chars:, bytes:, max:, join:, render:)
      @chars, @bytes, @max, @join, @render = chars, bytes, max, join, render
      @posts = [[]] # each a list of rendered blocks
    end

    def split(body)
      body.each { |block| block.each { |kind, text| place(kind, text) or return nil } }
      @posts.map.with_index { |blocks, i| with_note(blocks, i, @posts.size).join(@join) } if @posts.size <= @max
    end

    private

    # A literal fills what is left of the post it starts in; a text (a
    # paragraph) that doesn't fit there starts the next. False when even one
    # character doesn't fit a post, or there are too many.
    def place(kind, text)
      @posts << [] if kind == "text" && @posts.last.any? && !room?(kind, text)
      lines = text.lines
      until lines.empty?
        n = most(lines) { |some| room?(kind, some) }
        if n.positive?
          add(kind, lines.shift(n).join)
        elsif @posts.last.any?
          @posts << []
        else # a line too long for a post
          line = lines.shift
          letters = line[0, @chars].grapheme_clusters
          n = most(letters) { |some| room?(kind, some) }
          return false if n.zero?

          start = letters.first(n).join
          add(kind, start)
          lines.unshift(line.delete_prefix(start))
        end
        return false if @posts.size > @max
      end
      true
    end

    def add(kind, text) = @posts.last << @render.call({ kind => text })

    # Whether the last post also holds text, whatever the number of posts.
    def room?(kind, text)
      post = with_note([*@posts.last, @render.call({ kind => text })], @posts.size - 1, @max).join(@join)
      post.length <= @chars && post.bytesize <= @bytes
    end

    # How many of the first pieces, joined, the block says there is room for.
    def most(pieces)
      limit = [pieces.size, @chars].min
      over = (1..limit).bsearch { |n| !yield(pieces.first(n).join) }
      over ? over - 1 : limit
    end

    def with_note(blocks, index, total)
      return [note("Part #{index + 1} of #{total}"), *blocks] if index.positive?

      [*blocks, note("Continues in the next #{total == 2 ? "comment" : "#{total - 1} comments"}.")]
    end

    def note(text) = @render.call({ "text" => text })
  end
  private_constant :Splitter

  # What a post says, as a sha256 to compare with another reading of it: the
  # same however the service ends its lines, or blanks around the whole.
  # How many posts a body took, of the names of those sent (as in posts): the
  # item and its parts, or an added run and its.
  def self.parts(names) = names.count { |name| name == "item" || name.match?(/\A(part \d+|added \S+( part \d+)?)\z/) }

  def self.fingerprint(text) = Digest::SHA256.hexdigest(utf8(text.to_s).gsub(/\r\n?/, "\n").strip)

  # text's bytes read as UTF-8, any that are not replaced.
  def self.utf8(text) = text.dup.force_encoding(Encoding::UTF_8).scrub
end
