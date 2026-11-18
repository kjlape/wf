# frozen_string_literal: true

require "io/console"
require_relative "actions/answer"
require_relative "tui/app"
require_relative "tui/frame"
require_relative "tui/painter"
require_relative "tui/input"

module Wf
  # `wf tui`. The loop: input or tick -> App#update -> Frame.build -> Painter.
  # The only part of wf that requires a TUI gem.
  module Tui
    module_function

    # A real terminal: raw mode on the tty, the alternate screen, and both
    # restored however the loop ends.
    def start(store:, owner_key_id:, stdin:, out:, clock:, key: nil)
      painter = Painter.new(out)
      go = lambda do
        run(store: store, owner_key_id: owner_key_id, key: key, input: Input.new(stdin), painter: painter, clock: clock)
      end
      stdin.tty? ? stdin.raw { go.call } : go.call
    rescue Interrupt
      0
    end

    # A submitted answer goes through Actions::Answer, exactly as `wf answer`
    # does, and its result goes back to the App. After an Ok the store is
    # polled again at once, so the answered entry goes away.
    def run(store:, owner_key_id:, input:, painter:, clock:, interval: 1, key: nil)
      app = App.new(owner_key_id: owner_key_id, state_dir: store.root)
      painter.open
      polled = nil
      until app.quit?
        if polled.nil? || clock.now - polled >= interval
          app = app.update(poll(store, owner_key_id, clock.now))
          polled = clock.now
        end
        height, width = painter.size
        painter.paint(Frame.build(app, width: width, height: height))
        event = input.next_event([interval - (clock.now - polled), 0].max)
        app = app.update(event) if event
        next unless app.submit

        s = app.submit
        app = app.update(App::Answered.new(Actions::Answer.call(store: store, run: s.run, exit: s.exit, text: s.text,
                                                                key: key)))
        polled = nil if app.mode == :inbox
      end
      0
    ensure
      painter.close
    end

    def poll(store, owner_key_id, now)
      App::Poll.new(entries: Views::Inbox.build(store, owner_key_id: owner_key_id, now: now), now: now)
    rescue Store::Error => e
      App::Poll.new(entries: nil, now: now, error: e.message)
    end
  end
end
