# frozen_string_literal: true

require_relative "../visible"
require_relative "changes"

module Wf
  class Waiting
    # A request as its item on a service (PROTOCOL.md, version 2): what the
    # owner reads before a 👍 runs code on their machine. Every word that isn't
    # wf's own is in a literal block, made visible.
    #   request, runs: as Waiting keeps them, the runs to show, at least one;
    #   bundle: Waiting#bundle's, the request's; changes: Changes.find's.
    class Page
      ONE = ["Trust this workflow and start a run?", "This run was refused because its workflow isn't trusted yet:"].freeze
      SEVERAL = ["Trust this workflow and start %d runs?",
                 "These %d runs were refused because their workflow isn't trusted yet:"].freeze
      CHANGED = "What changed since the version you trusted on %s:"
      IN_FULL = "The workflow, in full:"
      TRUSTING = "Trusting it lets this code run on your machine, as you, in any project, from now on. " \
                 "Scripts and other files it uses are not shown."
      ANSWER = %(To answer, react to the comment below headed "React here". Nothing else here counts.)
      REACT = "React here\n\n👍 trust this workflow and start every run waiting on it\n👎 decline"
      TOO_LONG = "It's too long to show here, so it can't be approved here. Review it in wf, then run: wf trust %s. " \
                 "The run then starts by itself."
      ADDED = "Also waiting:"
      ADDED_STARTS = "A 👍 above now starts this run too, and a 👎 declines it."
      ADDED_TOO_LONG = "It starts once the workflow is trusted in wf."

      # The blocks of a run added to an item that's out already; too_long: it
      # went out as #too_long.
      def self.added(run, too_long: false)
        branch = [["branch", run["branch"]]] if run["branch"]
        [text(ADDED), rows(*asked(run), *branch, *asker(run)), text(too_long ? ADDED_TOO_LONG : ADDED_STARTS)]
      end

      def initialize(request, runs, bundle, changes)
        raise ArgumentError, "not the code of #{request["id"]}" unless bundle&.digest == request["digest"]

        @request = request
        @runs = runs
        @bundle = bundle
        @changes = changes
      end

      def item = { title: title, body: [*refused, *code, Page.text(TRUSTING), Page.text(ANSWER)], react: REACT }

      # In place of an item that doesn't fit: nothing on it can be an answer.
      def too_long
        { title: title, body: [*refused, Page.text(TRUSTING), Page.text(format(TOO_LONG, @bundle.digest))] }
      end

      class << self
        def text(words) = { text: words }
        def literal(text) = { literal: text }

        # [label, value]s as a block, a line each. The further lines of a value
        # that has them are under its first, where no label can be.
        def rows(*pairs)
          literal(pairs.map { |label, value| label.ljust(11) + value.gsub("\n", "\n#{" " * 11}") }.join("\n"))
        end

        # What a run was asked to do, and by whom, as rows.
        def asked(run)
          [["workflow", Visible.line(run["workflow"])], ["request", Visible.call(run["request"])],
           *run["inputs"].map { |name, value| ["input", "#{Visible.line(name)} = #{Visible.call(value)}"] }]
        end

        def asker(run)
          role, id = run["asked_by"]&.values_at("role", "run")
          role ? [["asked by", "#{Visible.line(role)}, in run #{Visible.line(id)}"]] : []
        end
      end

      private

      def title = "Trust and run #{Visible.line(@runs.first["workflow"])}? (#{Visible.line(@request["project"])})"

      # What's asked, and each run's block.
      def refused
        words = @runs.one? ? ONE : SEVERAL.map { |line| format(line, @runs.size) }
        [*words.map { |line| Page.text(line) }, *@runs.map { |run| block(run) }]
      end

      def block(run)
        project = Visible.line(@request["project"])
        project += " (branch #{Visible.line(run["branch"])})" if run["branch"]
        Page.rows(["project", project], *Page.asked(run), *Page.asker(run))
      end

      def code
        return [Page.text(format(CHANGED, @changes.since)), *@changes.diffs.map { |diff| source(diff) }] if @changes

        [Page.text(IN_FULL), *@bundle.sources.flat_map { |path, code| [Page.literal(Visible.line(path)), source(whole(code))] }]
      end

      # Code says it when its last line has no end, as a diff does.
      def whole(code) = code.empty? || code.end_with?("\n") ? code : "#{code}\n\\ No newline at end of file\n"

      # In code a carriage return is named even at a line's end, or a change of
      # line ends would show no difference.
      def source(code) = Page.literal(Visible.call(code.b.gsub("\r", "<U+000D>")))
    end
  end
end
