# frozen_string_literal: true

require "io/console"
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
    def start(store:, owner_key_id:, stdin:, out:, clock:)
      painter = Painter.new(out)
      go = -> { run(store: store, owner_key_id: owner_key_id, input: Input.new(stdin), painter: painter, clock: clock) }
      stdin.tty? ? stdin.raw { go.call } : go.call
    rescue Interrupt
      0
    end

    def run(store:, owner_key_id:, input:, painter:, clock:, interval: 1)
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
