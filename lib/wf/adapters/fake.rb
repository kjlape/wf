# frozen_string_literal: true

require "open3"
require_relative "../adapter"

module Wf
  module Adapters
    # Plays scripted agents for acceptance tests. Actions run one per runner
    # poll: the fake clock's sleep ticks the adapter, so event order is exactly
    # script order.
    #
    #   status_after_launch: idle
    #   on_prompt:                     # prompts for any role not listed under roles:
    #     - - { status: busy }
    #       - { post: { exit: done, text: "..." } }
    #       - { post: { exit: done, text: "...", from: dev } }   # posted with dev's env
    #       - { ask: { text: "...", options: ["Spaces: why", "Tabs"] } }
    #                                      # wf ask, with the tab's env (options: optional, each an --option)
    #       - { wait: 2 }
    #       - { write: { path: bin/test, text: "..." } }   # relative to the launch cwd
    #       - { commit: "message" }        # git add -A and commit in the launch cwd
    #       - { status: idle }
    #       - { gone: "herdr ..." }        # the mux goes away: every later call raises Unavailable
    #   open_tabs: [t1, t2]            # tabs some earlier run left open (wf clean)
    #   open_tabs:                     # one an earlier process launched, its agent still at work
    #     - { tab: fake-tab-1, pane: fake-pane-1, status: busy, env: { WF_RUN: ... }, queue: [ ...actions ] }
    #   unreachable: true              # window_exists? and close raise, like a stopped herdr
    #   bind_error: "herdr: ..."       # bind! raises it
    #   unseen_hint: "herdr: ..."      # the agent_unseen hint (default none)
    #   roles:                         # per-role scripts, keyed by WF_ROLE
    #     reviewer:
    #       status_after_launch: idle
    #       on_prompt: [ ... ]
    #
    # Each launch gets its own handle (fake-tab-N, fake-pane-N) with its own
    # status, liveness, env and cwd.
    class Fake < Adapter
      # One launched tab: its own state and the actions its prompts queued.
      # A fixed identity, so a scripted commit needs no git config.
      COMMIT_ENV = { "GIT_AUTHOR_NAME" => "wf-fake", "GIT_AUTHOR_EMAIL" => "wf-fake@example.invalid",
                     "GIT_COMMITTER_NAME" => "wf-fake", "GIT_COMMITTER_EMAIL" => "wf-fake@example.invalid" }.freeze

      Tab = Struct.new(:handle, :role, :env, :cwd, :status, :alive, :queue, :restoring, keyword_init: true)

      RESTORE_POLL = 0.5

      attr_reader :post_results, :ask_results, :prompts, :launches, :notifications, :focused

      # post: ->(env, exit, text) { exit_code } — the real write path, in-process.
      # ask: ->(env, text, options) { exit_code } — wf ask's write path, in-process.
      def initialize(script, clock:, post:, ask: nil)
        super()
        @script = script
        @post = post
        @ask = ask
        @ask_results = []
        @on_prompt = entries(script["on_prompt"])
        @roles = (script["roles"] || {}).to_h do |role, s|
          [role.to_s, { "status_after_launch" => s["status_after_launch"], "on_prompt" => entries(s["on_prompt"]) }]
        end
        @tabs = Array(script["open_tabs"]).map do |t|
          next Tab.new(handle: Handle.new(t, t.sub(/\At/, "p")), status: :idle, alive: true, queue: []) if t.is_a?(String)

          Tab.new(handle: Handle.new(t["tab"], t["pane"]), status: t.fetch("status", "idle").to_sym, alive: true,
                  env: t["env"], queue: Array(t["queue"]))
        end
        @prompts = []
        @notifications = []
        @focused = []
        @launches = []
        @post_results = []
        clock.on_tick { tick }
      end

      def capabilities = Array(@script.fetch("capabilities", ["status"])).map(&:to_sym)

      def unseen_hint = @script["unseen_hint"]

      def launch(command:, env:, cwd:, label:, group: nil)
        gone!
        @launches << { command: command, env: env, cwd: cwd, label: label, group: group }
        n = @tabs.size + 1 # after any open_tabs, so a launch never reuses their ids
        role = env["WF_ROLE"].to_s
        after = @roles.dig(role, "status_after_launch") || @script.fetch("status_after_launch", "idle")
        tab = Tab.new(handle: Handle.new("fake-tab-#{n}", "fake-pane-#{n}"), role: role, env: env, cwd: cwd,
                      status: after.to_sym, alive: true, queue: [])
        @tabs << tab
        tab.handle
      end

      def send_text(handle, text)
        gone!
        tab = tab!(handle)
        source = @roles.key?(tab.role) ? @roles[tab.role]["on_prompt"] : @on_prompt
        entry = source.shift
        unless entry
          seen = @prompts.count { |p| p[:role] == tab.role }
          raise Error, "fake adapter: prompt #{seen + 1} for role #{tab.role} arrived but the script has only " \
                       "#{seen} on_prompt entr#{seen == 1 ? "y" : "ies"} for it:\n#{text}"
        end
        @prompts << { role: tab.role, text: text }
        tab.queue.concat(entry)
      end

      def status(handle) = gone! || tab!(handle).status
      def alive?(handle) = gone! || tab!(handle).alive
      def close(handle)
        gone!
        unreachable!
        tab = @tabs.find { |t| t.handle.window_id == handle.window_id }
        return unless tab

        tab.alive = false
        tab.queue.clear # a closed tab's agent does nothing more
      end

      def notify(title:, body:) = @notifications << { title: title, body: body }
      def focus(handle) = (@focused << handle.window_id) && nil

      def window_exists?(handle)
        gone!
        unreachable!
        @tabs.any? { |t| t.handle.window_id == handle.window_id && t.alive }
      end

      # Plays a reboot: herdr has the tab, its agent's process comes back
      # after polls polls of #await_agent, idle and with its turn cut off.
      def restoring(tab_id, polls)
        tab = @tabs.find { |t| t.handle.window_id == tab_id } or raise Error, "fake adapter: unknown tab #{tab_id}"
        tab.alive = false
        tab.status = :idle
        tab.queue.clear
        tab.restoring = polls
      end

      # A restoring tab is :back when its polls fit in grace (one poll each
      # Herdr::POLL seconds), :lost otherwise; no clock tick passes meanwhile.
      def await_agent(handle, command:, grace:) # rubocop:disable Lint/UnusedMethodArgument
        gone!
        tab = @tabs.find { |t| same?(t.handle, handle) } or return :lost
        if tab.restoring && tab.restoring <= grace / RESTORE_POLL
          tab.restoring = nil
          tab.alive = true
        end
        tab.alive ? :back : :lost
      end

      # The mux is back after a gone action.
      def back! = @gone = nil

      def unplayed
        @tabs.sum { |t| t.queue.size } + @on_prompt.sum(&:size) + @roles.values.sum { |r| r["on_prompt"].sum(&:size) }
      end

      def bind!
        raise Error, @script["bind_error"] if @script["bind_error"]

        []
      end

      private

      def unreachable!
        raise Error, "fake adapter: unreachable" if @script["unreachable"]
      end

      def gone!
        raise Unavailable, "herdr went away (#{@gone})" if @gone
      end

      def entries(list) = Array(list).map { |entry| Array(entry) }

      # The fake tags nothing, so a handle's run is not compared.
      def same?(a, b) = a.window_id == b.window_id && a.pane_id == b.pane_id

      def tab!(handle)
        @tabs.find { |t| same?(t.handle, handle) } or raise Error, "fake adapter: unknown handle #{handle.to_a.inspect}"
      end

      # One action per tab per poll, in launch order. Steps are sequential, so
      # in practice only the current step's tab has actions queued.
      def tick
        @tabs.each do |tab|
          action = tab.queue.shift or next
          play(tab, action)
        end
      end

      def play(tab, action)
        raise Error, "fake adapter: an action must have exactly one key: #{action.inspect}" unless action.size == 1

        key, value = action.first
        case key
        when "status"
          if value == "exit"
            tab.alive = false
            tab.status = :unknown
          else
            tab.status = value.to_sym
          end
        when "post"
          env = tab.env
          if (from = value["from"])
            env = @tabs.find { |t| t.role == from.to_s }&.env or
              raise Error, "fake adapter: post from #{from}, but no tab was launched for that role"
          end
          @post_results << @post.call(env, value.fetch("exit").to_s, value.fetch("text").to_s)
        when "ask"
          raise Error, "fake adapter: an ask action, but no ask write path was given" unless @ask

          @ask_results << @ask.call(tab.env, value.fetch("text").to_s, Array(value["options"]).map(&:to_s))
        when "write"
          path = File.expand_path(value.fetch("path"), tab.cwd)
          raise Error, "fake adapter: write outside the agent's cwd: #{path}" unless path.start_with?("#{tab.cwd}/")

          File.write(path, value.fetch("text"))
        when "commit"
          out, st = Open3.capture2e("git", "-C", tab.cwd, "add", "-A")
          out, st = Open3.capture2e(COMMIT_ENV, "git", "-C", tab.cwd, "commit", "--quiet", "-m", value.to_s) if st.success?
          raise Error, "fake adapter: commit failed: #{out}" unless st.success?
        when "gone"
          @gone = value.to_s
        when "wait"
          tab.queue.unshift({ "wait" => value - 1 }) if value > 1
        else
          raise Error, "fake adapter: unknown action #{key.inspect}"
        end
      end
    end
  end
end
