# frozen_string_literal: true

require "json"
require "digest"
require "pathname"

module Wf
  # A workflow file and every Ruby file it loads with require_relative (cycle
  # decoupling-core 05), read before anything is evaluated, so the trust
  # digest covers them all and what runs is what was hashed.
  #
  # A workflow with no helpers is its own bytes, so its digest is the sha256
  # of workflow.rb, as before. With helpers, the bytes are HEADER and a JSON
  # list of {path, source}, the workflow first; paths are relative to the
  # workflow's directory. Those bytes are the bound blob a resume loads.
  class Bundle
    HEADER = "# wf bundle 1\n"

    attr_reader :sources, :bytes, :digest

    # sources: { relative path => source }, the workflow first.
    def initialize(sources)
      # Such a file's bytes, and so its digest, could be another bundle's:
      # trusting the one would trust the other, whose code reads differently.
      if sources.size == 1 && sources.values.first.b.start_with?(HEADER)
        raise DSL::Error, "wf: #{sources.keys.first} starts as wf's own bundles do (#{HEADER.chomp}); take that line out"
      end

      @sources = sources.freeze
      @bytes = if sources.size == 1
                 sources.values.first.b
               else
                 list = sources.map { |path, source| { "path" => path, "source" => source } }
                 "#{HEADER}#{JSON.generate("files" => list)}\n".b
               end.freeze
      @digest = Digest::SHA256.hexdigest(@bytes)
    end

    def files = @sources.keys

    # Whether any file calls name with no receiver (`agent :dev, ...`), read
    # without evaluating: the daemon asks whether a run's workflow has an
    # agent, so needs the mux.
    def calls?(name) = !receiverless_calls(name).first.nil?

    # The `mux` call's kind and literal socket:, {kind:, socket:}, read
    # without evaluating (Muxes.of_run); nil when no file has one or its kind
    # is not a symbol literal.
    def mux_call
      call = receiverless_calls(:mux).first or return
      kind, *rest = call.arguments&.arguments
      return unless kind.is_a?(Prism::SymbolNode)

      socket = rest.grep(Prism::KeywordHashNode).flat_map(&:elements).find do |el|
        el.is_a?(Prism::AssocNode) && el.key.is_a?(Prism::SymbolNode) && el.key.unescaped == "socket"
      end&.value
      { kind: kind.unescaped.to_sym, socket: socket.is_a?(Prism::StringNode) ? socket.unescaped : nil }
    end

    def main = @sources.values.first
    def main_path = @sources.keys.first

    # Lazily, each receiverless call to name in every file, breadth first.
    private def receiverless_calls(name)
      Enumerator.new do |y|
        @sources.each_value do |source|
          queue = [Prism.parse(source).value]
          until queue.empty?
            node = queue.shift
            next unless node

            y << node if node.is_a?(Prism::CallNode) && node.name == name && node.receiver.nil?
            queue.concat(node.compact_child_nodes)
          end
        end
      end.lazy
    end

    # Reads path and, depth first, each file it require_relative's.
    def self.read(path, display: File.basename(path))
      dir = File.dirname(File.expand_path(path))
      sources = {}
      visit(File.expand_path(path), display, dir, sources)
      new(sources)
    end

    # The bundle stored bytes are (a resume's bound blob), whichever form.
    def self.parse(bytes, display: "workflow.rb")
      text = bytes.dup.force_encoding(Encoding::UTF_8)
      return new(display => text) unless text.start_with?(HEADER)

      list = JSON.parse(text.delete_prefix(HEADER)).fetch("files")
      new(list.to_h { |f| [f.fetch("path"), f.fetch("source")] })
    end

    # A helper's key: its path relative to the workflow's directory.
    def self.key(file, dir) = Pathname.new(file).relative_path_from(Pathname.new(dir)).cleanpath.to_s

    # The key require_relative name means from the file keyed from (lexical,
    # as key is), so a bundle resolves the same without the files.
    def self.resolve(from, name)
      name = "#{name}.rb" unless name.end_with?(".rb")
      Pathname.new(File.dirname(from)).join(name).cleanpath.to_s
    end

    def self.visit(file, key, dir, sources)
      return if sources.key?(key)

      source = File.binread(file).force_encoding(Encoding::UTF_8)
      sources[key] = source
      requires(source, key).each do |name, line|
        # Keys are relative to the workflow's directory, and resolve joins
        # lexically, so an absolute name could be hashed but never loaded.
        if Pathname.new(name).absolute?
          raise DSL::Error, "#{key}:#{line}: require_relative #{name.inspect}: helpers must be relative paths " \
                            "beside the workflow, not absolute ones"
        end

        # absolute_path, as require_relative does: no ~ expansion.
        target = File.absolute_path(name.end_with?(".rb") ? name : "#{name}.rb", File.dirname(file))
        unless File.file?(target)
          raise DSL::Error, "#{key}:#{line}: require_relative #{name.inspect}: #{target} not found"
        end

        visit(target, key(target, dir), dir, sources)
      end
    end

    # [name, line] of each require_relative call; one whose argument is not a
    # plain string literal is refused, since trust could not follow it.
    def self.requires(source, key)
      found = []
      queue = [Prism.parse(source).value]
      until queue.empty?
        node = queue.shift
        next unless node

        if node.is_a?(Prism::CallNode) && node.name == :require_relative && node.receiver.nil?
          args = node.arguments&.arguments || []
          unless args.size == 1 && args.first.is_a?(Prism::StringNode)
            raise DSL::Error, "#{key}:#{node.location.start_line}: require_relative needs a string literal, " \
                              "so the trust digest can cover the file it loads"
          end

          found << [args.first.unescaped, node.location.start_line]
        end
        queue.concat(node.compact_child_nodes)
      end
      found.sort_by(&:last)
    end
  end
end
