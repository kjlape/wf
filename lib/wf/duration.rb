# frozen_string_literal: true

# `turn_timeout: 2.hours` in a workflow file. Durations are plain seconds.
# Defined only when absent so ActiveSupport (or similar) keeps its own.
class Numeric
  { second: 1, minute: 60, hour: 3600 }.each do |unit, factor|
    [unit, :"#{unit}s"].each do |name|
      define_method(name) { self * factor } unless method_defined?(name)
    end
  end
end
