# frozen_string_literal: true

require "securerandom"

module Wf
  # Generates short run ids like "r-ab12".
  class RunIds
    def next = "r-#{SecureRandom.hex(2)}"
  end

  # Hands out a fixed list of ids, for tests.
  class SequenceIds
    def initialize(ids)
      @ids = ids.dup
    end

    def next = @ids.shift || raise("SequenceIds exhausted")
  end
end
