# frozen_string_literal: true

module Wf
  # Named run inputs (cycle decoupling-core 04): `--input name=value`, given
  # before the request on the command line, or as the request's leading lines
  # in the TUI's start form. Values are strings; what they mean is the
  # workflow's business.
  module RunInputs
    class Error < StandardError; end

    NAME = /\A[a-z][a-z0-9_]*\z/
    FLAG = "--input"
    LINE = /\A#{FLAG}[ =]/
    USAGE = "--input name=value (a lower-case name, then =, then the value)"

    module_function

    # [inputs, the rest of args] from leading `--input k=v` or `--input=k=v`.
    def parse_args(args)
      inputs = {}
      rest = args.dup
      while (arg = rest.first) && (arg == FLAG || arg.start_with?("#{FLAG}="))
        rest.shift
        pair = arg == FLAG ? rest.shift : arg.delete_prefix("#{FLAG}=")
        add(inputs, pair)
      end
      [inputs.freeze, rest]
    end

    # [inputs, the request] from a request whose leading lines are
    # `--input k=v` or `--input=k=v`.
    def parse_text(text)
      lines = text.lines
      inputs = {}
      while (line = lines.first)&.match?(LINE)
        lines.shift
        add(inputs, line.chomp.delete_prefix(FLAG)[1..].strip)
      end
      [inputs.freeze, lines.join]
    end

    # The words a command line passes for inputs.
    def to_args(inputs) = inputs.flat_map { |k, v| [FLAG, "#{k}=#{v}"] }

    def add(inputs, pair)
      name, value = pair.to_s.split("=", 2)
      raise Error, "wf: #{pair.inspect} is not #{USAGE}" unless value && name.match?(NAME)
      raise Error, "wf: input #{name} is given twice" if inputs.key?(name)

      inputs[name] = value
    end
  end
end
