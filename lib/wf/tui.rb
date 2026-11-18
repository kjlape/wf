# frozen_string_literal: true

require "io/console"
require_relative "actions/answer"
require_relative "actions/reply"
require_relative "views/runs"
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

    # A blob the App asks for is read here and handed back as App::Loaded.
    # A submitted answer goes through Actions::Answer, exactly as `wf answer`
    # does, and its result goes back to the App. After an Ok the store is
    # polled again at once, so the answered entry goes away. The store is
    # also polled at once when the App lacks the run view or list it shows.
    def run(store:, owner_key_id:, input:, painter:, clock:, interval: 1, key: nil)
      app = App.new(owner_key_id: owner_key_id, state_dir: store.root)
      painter.open
      polled = nil
      until app.quit?
        if polled.nil? || app.wants_poll? || clock.now - polled >= interval
          app = app.update(poll(store, owner_key_id, clock.now, app))
          polled = clock.now
        end
        height, width = painter.size
        app = app.update(App::Resize.new(height: height, width: width)) if [height, width] != [app.height, app.width]
        painter.paint(Frame.build(app, width: width, height: height))
        event = input.next_event([interval - (clock.now - polled), 0].max)
        app = app.update(event) if event
        app = app.update(load(store, app.load)) if app.load
        next unless app.submit

        app = app.update(App::Answered.new(submit(store, app.submit, key)))
        polled = nil unless app.mode == :form
      end
      0
    ensure
      painter.close
    end

    # An answer goes through Actions::Answer and a reply through
    # Actions::Reply, exactly as `wf answer` and `wf reply` do.
    def submit(store, s, key, answer: Actions::Answer, reply: Actions::Reply)
      if s.kind == :reply
        reply.call(store: store, run: s.run, text: s.text, key: key)
      else
        answer.call(store: store, run: s.run, exit: s.exit, text: s.text, key: key)
      end
    end

    # The inbox always (a from the run view needs its entry), plus the run
    # view or the runs list when the App shows one.
    def poll(store, owner_key_id, now, app = nil)
      App::Poll.new(entries: Views::Inbox.build(store, owner_key_id: owner_key_id, now: now), now: now,
                    view: app&.viewing && Views::Run.build(store, run: app.viewing, now: now),
                    runs: (Views::Runs.build(store, now: now) if app&.mode == :runs), live: store.live_runs.size)
    rescue Store::Error => e
      App::Poll.new(entries: nil, now: now, error: e.message)
    end

    def load(store, request)
      App::Loaded.new(ref: request.ref, text: store.blob(request.ref))
    rescue Store::Error => e
      App::Loaded.new(ref: request.ref, error: e.message)
    end
  end
end
