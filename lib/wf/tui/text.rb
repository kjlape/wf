# frozen_string_literal: true

module Wf
  module Tui
    # Line helpers shared by the App (the pager's scroll limits) and the
    # Frame. One character is one column.
    module Text
      TAB = 8

      module_function

      # Text as lines no wider than width (width 0: unwrapped). A trailing
      # newline adds no empty line.
      def wrap(text, width)
        text.to_s.chomp.split("\n", -1).flat_map do |line|
          width.positive? && line.length > width ? line.scan(/.{1,#{width}}/) : [line]
        end
      end

      # Tabs as spaces to the next multiple of TAB.
      def expand_tabs(text)
        text.to_s.gsub(/^[^\n]*\t[^\n]*$/) do |line|
          line.split("\t", -1).each_with_index.reduce(+"") do |out, (part, i)|
            out << " " * (TAB - (out.length % TAB)) if i.positive?
            out << part
          end
        end
      end

      # Exactly width characters: control characters as spaces, cut or padded.
      def fit(line, width) = line.gsub(/[[:cntrl:]]/, " ")[0, width].ljust(width)
    end
  end
end
