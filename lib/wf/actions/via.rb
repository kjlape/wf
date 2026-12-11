# frozen_string_literal: true

require_relative "../store"
require_relative "../write_path"

module Wf
  module Actions
    # Where an answer given through a hook came from: {hook, author, url}, as
    # Reply and Answer sign it (cycles inbox-hooks 04, trust-and-step-hooks 03).
    module Via
      module_function

      # via as the payload records it, or a refusal saying what was wrong.
      def payload(via)
        field = ->(name) { via[name.to_sym] || via[name] if via.is_a?(Hash) }
        if %w[hook author].any? { |f| !field.(f).is_a?(String) || field.(f).strip.empty? }
          reject "wf: the answer's via needs a hook and an author."
        end
        %w[hook author url].to_h do |f|
          value = field.(f)
          reject "wf: the answer's via #{f} is not a string." unless value.nil? || value.is_a?(String)
          if value && value.bytesize > Store::INLINE_CAP
            reject "wf: the answer's via #{f} is #{value.bytesize} bytes; the limit is #{Store::INLINE_CAP}."
          end
          [f, value]
        end
      end

      def reject(why)
        raise WritePath::Rejected.new(WritePath::BAD_SHAPE, "#{why}\nwf: nothing was recorded.")
      end
    end
  end
end
