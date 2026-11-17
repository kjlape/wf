# frozen_string_literal: true

require_relative "../adapter"

module Wf
  module Adapters
    # Plays a scripted agent for acceptance tests. Actions run one per runner
    # poll: the fake clock's sleep ticks the adapter, so event order is exactly
    # script order.
    #
    #   status_after_launch: idle
    #   on_prompt:
    #     - - { status: busy }
    #       - { post: { exit: done, text: "..." } }
    #       - { wait: 2 }
    #       - { write: { path: bin/test, text: "..." } }   # relative to the launch cwd
    #       - { status: idle }
    class Fake < Adapter
      attr_reader :post_results, :prompts, :launches

      # post: ->(env, exit, text) { exit_code } — the real write path, in-process.
      def initialize(script, clock:, post:)
        super()
        @script = script
        @post = post
        @on_prompt = Array(script["on_prompt"]).map { |entry| Array(entry) }
        @queue = []
        @prompts = []
        @launches = []
        @post_results = []
        @status = :unknown
        @alive = false
        clock.on_tick { tick }
      end

      def capabilities = Array(@script.fetch("capabilities", ["status"])).map(&:to_sym)

      def launch(command:, env:, cwd:, label:, group: nil)
        @launches << { command: command, env: env, cwd: cwd, label: label, group: group }
        @env = env
        @cwd = cwd
        @alive = true
        @status = @script.fetch("status_after_launch", "idle").to_sym
        Handle.new("fake-tab-#{@launches.size}", "fake-pane-#{@launches.size}")
      end

      def send_text(_handle, text)
        entry = @on_prompt.shift
        unless entry
          raise Error, "fake adapter: prompt #{@prompts.size + 1} arrived but the script has only " \
                       "#{@prompts.size} on_prompt entr#{@prompts.size == 1 ? "y" : "ies"}:\n#{text}"
        end
        @prompts << text
        @queue.concat(entry)
      end

      def status(_handle) = @status
      def alive?(_handle) = @alive
      def close(_handle) = @alive = false

      def unplayed = @queue.size + @on_prompt.sum(&:size)

      private

      def tick
        action = @queue.shift or return
        raise Error, "fake adapter: an action must have exactly one key: #{action.inspect}" unless action.size == 1

        key, value = action.first
        case key
        when "status"
          if value == "exit"
            @alive = false
            @status = :unknown
          else
            @status = value.to_sym
          end
        when "post"
          @post_results << @post.call(@env, value.fetch("exit").to_s, value.fetch("text").to_s)
        when "write"
          path = File.expand_path(value.fetch("path"), @cwd)
          raise Error, "fake adapter: write outside the agent's cwd: #{path}" unless path.start_with?("#{@cwd}/")

          File.write(path, value.fetch("text"))
        when "wait"
          @queue.unshift({ "wait" => value - 1 }) if value > 1
        else
          raise Error, "fake adapter: unknown action #{key.inspect}"
        end
      end
    end
  end
end
