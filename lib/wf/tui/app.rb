# frozen_string_literal: true

module Wf
  module Tui
    # The TUI's state, and update(event) -> a new state. Gem-free and pure:
    # events are key symbols from Input (:up, :down, :enter, :quit) or a Poll
    # with what the store returned.
    #
    # The selection is held by run id, so it stays on the same run when a poll
    # reorders the list; when that run vanishes it moves to the entry that
    # followed it.
    App = Data.define(:owner_key_id, :state_dir, :entries, :selected_run, :now, :mode, :text, :quit, :error) do
      def initialize(owner_key_id:, state_dir:, entries: [], selected_run: nil, now: nil, mode: :inbox, text: "",
                     quit: false, error: nil)
        super
      end

      def quit? = quit
      def selected = entries.index { |e| e.run == selected_run }

      def update(event)
        case event
        when App::Poll then poll(event)
        when :up then move(-1)
        when :down then move(1)
        when :quit then with(quit: true)
        else self
        end
      end

      private

      def move(by)
        return self if entries.empty?

        with(selected_run: entries[(selected + by).clamp(0, entries.size - 1)].run)
      end

      def poll(event)
        return with(now: event.now, error: event.error) unless event.entries

        with(entries: event.entries, now: event.now, error: event.error, selected_run: follow(event.entries))
      end

      def follow(fresh)
        runs = fresh.map(&:run)
        return selected_run if runs.include?(selected_run)

        old = entries.map(&:run)
        after = selected ? old.drop(selected + 1) : old
        after.find { |r| runs.include?(r) } || (selected ? runs.last : runs.first)
      end
    end

    App::Poll = Data.define(:entries, :now, :error) do
      def initialize(entries:, now:, error: nil) = super
    end
  end
end
