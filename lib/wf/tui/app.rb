# frozen_string_literal: true

require_relative "../actions/answer"

module Wf
  module Tui
    # The TUI's state, and update(event) -> a new state. Gem-free and pure:
    # events are what Input yields (key symbols such as :up, :enter, :tab,
    # :submit, :escape, :quit, or a printable character as a String), a Poll
    # with what the store returned, or Answered with what Actions::Answer
    # returned.
    #
    # The selection is held by run id, so it stays on the same run when a poll
    # reorders the list; when that run vanishes it moves to the entry that
    # followed it.
    #
    # Enter on a waiting entry the owner can answer opens the answer form
    # (mode :form). The form copies what it needs from the entry, so a poll
    # that drops the entry leaves it open. Submitting does no I/O: it sets
    # `submit`, the loop runs the action, and feeds back Answered.
    App = Data.define(:owner_key_id, :state_dir, :entries, :selected_run, :now, :mode, :text, :quit, :error,
                      :form, :submit, :notice) do
      def initialize(owner_key_id:, state_dir:, entries: [], selected_run: nil, now: nil, mode: :inbox, text: "",
                     quit: false, error: nil, form: nil, submit: nil, notice: nil)
        super
      end

      def quit? = quit
      def selected = entries.index { |e| e.run == selected_run }
      def selected_entry = selected && entries[selected]

      def update(event)
        case event
        when App::Poll then poll(event)
        when App::Answered then answered(event.result)
        when :quit then with(quit: true)
        else mode == :form ? form_key(event) : inbox_key(event)
        end
      end

      private

      def inbox_key(event)
        app = notice ? with(notice: nil) : self
        case event
        when :up then app.move(-1)
        when :down then app.move(1)
        when :enter then app.open
        when "q" then app.with(quit: true)
        else app
        end
      end

      def form_key(event)
        return self if submit

        case event
        when :escape then with(mode: :inbox, form: nil, text: "")
        when :tab, :right then with(form: form.pick(1))
        when :left then with(form: form.pick(-1))
        when :enter then with(text: "#{text}\n")
        when :backspace then with(text: text[0...-1])
        when :submit then with(submit: App::Submit.new(run: form.run, exit: form.exit, text: text))
        when String then with(text: text + event)
        else self
        end
      end

      def answered(result)
        if result.is_a?(Actions::Answer::Ok)
          with(mode: :inbox, notice: "answered #{submit&.run}: #{submit&.exit}", form: nil, submit: nil, text: "")
        else
          with(submit: nil, form: form&.with(message: result.message))
        end
      end

      protected

      def move(by)
        return self if entries.empty?

        with(selected_run: entries[(selected + by).clamp(0, entries.size - 1)].run)
      end

      def open
        e = selected_entry
        return self unless e

        case e.kind
        when :waiting
          if e.read_only
            return with(notice: "#{e.run} is read-only here: it is bound to key #{e.bound_key_id}, not yours")
          end

          with(mode: :form, text: "", form: App::Form.new(run: e.run, step: e.step, question: e.question.to_s,
                                                          exits: e.exits))
        when :blocked then with(notice: "#{e.run} is blocked (#{e.reason}); see wf show #{e.run}")
        when :stale then with(notice: "#{e.run} is stale (no runner); see wf show #{e.run}")
        else self
        end
      end

      private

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

    # The answer form's fixed part; the text being typed is App#text.
    App::Form = Data.define(:run, :step, :question, :exits, :choice, :message) do
      def initialize(run:, step:, question:, exits:, choice: 0, message: nil) = super

      def exit = exits[choice]
      def pick(by) = exits.empty? ? self : with(choice: (choice + by) % exits.size)
    end

    # What the owner asked to answer; the loop hands it to Actions::Answer.
    App::Submit = Data.define(:run, :exit, :text)
    # What Actions::Answer returned: Ok or Rejected.
    App::Answered = Data.define(:result)
  end
end
