# frozen_string_literal: true

require_relative "../actions/answer"
require_relative "../actions/reply"
require_relative "../actions/dismiss"
require_relative "text"
require_relative "buttons"
require_relative "start_run"
require_relative "../run_inputs"

module Wf
  module Tui
    # The TUI's state, and update(event) -> a new state. Gem-free and pure:
    # events are what Input yields (key symbols such as :up, :enter, :tab,
    # :submit, :escape, :quit, or a printable character as a String), a Poll
    # with what the store returned, Answered with what Actions::Answer
    # returned, Loaded with a blob the loop read, or Resize with the screen
    # size.
    #
    # Modes:
    #   :inbox  what needs the owner. The selection is held by run id, so it
    #           stays on the same run when a poll reorders the list; when that
    #           run vanishes it moves to the entry that followed it.
    #   :runs   every run, newest first (r from the inbox).
    #   :run    one run's Views::Run (v on an inbox entry, enter or v on the
    #           runs list), polled live; up/down pick a step row.
    #   :pager  a step's result blob (enter on a step row), the form's
    #           question (ctrl-o in the form), or a blocked run's text (enter
    #           on a blocked inbox entry), scrollable. Esc goes back to where
    #           it was opened (Pager#back); the form keeps its text, exit and
    #           message meanwhile.
    #   :form   the answer form (enter on a waiting inbox entry you own, or a
    #           on the run view of one), or the reply form, with no exits,
    #           for an asked entry, or the dismiss form (d on a blocked entry
    #           or its run view: the blocked text, no exits, a note), or the
    #           start form (n: the workflows to pick, the request), or the stop
    #           form (S on the inbox: one line, the why; enter asks the loop to
    #           stop every run). It copies what it needs, so a poll that drops
    #           the entry leaves it open.
    # Enter on a stale or a paused entry asks first (confirm), y resumes it:
    # a stale run as `wf resume` (a tab, or the daemon while it runs), a
    # paused one in the daemon only.
    # D on a run a terminal holds ([in a terminal]: an inbox entry, a runs
    # list row or the run screen) asks first too (ConfirmDetach), and y asks
    # the loop to run `wf detach <run>` (detach).
    # machine: the last poll's App::Machine (a stop under way, the daemon's
    # wf, failing inbox hooks), for the top line.
    # ignored_seen: every ignored hook reply a poll has brought, nil until one
    # could tell; ignored_new: those that came since, until each has been the
    # notice (in turn, waiting for a notice, an error or a form to go).
    # Esc goes back one level; q quits everywhere but the form. A Pick (a
    # tap on an entry) selects it, and a second one opens it.
    #
    # hushed: the error a tap on it hid (Frame::ACK). Polls that repeat it
    # keep it hidden; a different error, or the same one after a good poll,
    # shows again.
    #
    # drafts: run => the text of a form on it that was refused as stale (what
    # it answered is over), as it stood when Esc closed it. The next answer
    # or reply form on that run offers it (draft): ctrl-r moves it into the
    # form, and only then can it be sent. It lives as long as the TUI.
    #
    # behind: workflow.rb pins a wf older than this one, with migration steps
    # since (the pin), shown on the top line until a poll finds it migrated.
    #
    # outdated: a poll found the code on disk newer than the code running.
    # It stays set (the running code cannot get newer). R, anywhere but the
    # form and only while outdated, asks the loop to restart (restart?).
    #
    # The App does no I/O. It asks: wants_poll? when it lacks the run view or
    # runs list its mode shows, `load` for a blob, `submit` for an answer, a
    # reply or a dismissal, `clean` for a one-run clean (c on the runs list or
    # the run view).
    App = Data.define(:owner_key_id, :state_dir, :entries, :selected_run, :now, :mode, :text, :quit, :error,
                      :form, :submit, :notice, :viewing, :view, :row, :run_from, :runs, :runs_selected, :load,
                      :pager, :height, :width, :live, :outdated, :restart, :clean, :untrusted,
                      :review, :trust, :workflows, :focus, :confirm, :resume, :hushed, :behind, :machine, :stop,
                      :detach, :ignored_seen, :ignored_new, :drafts) do
      def initialize(owner_key_id:, state_dir:, entries: [], selected_run: nil, now: nil, mode: :inbox, text: "",
                     quit: false, error: nil, form: nil, submit: nil, notice: nil, viewing: nil, view: nil, row: 0,
                     run_from: :inbox, runs: nil, runs_selected: nil, load: nil, pager: nil, height: 24, width: 80,
                     live: 0, outdated: false, restart: false, clean: nil, untrusted: nil, review: nil,
                     trust: nil, workflows: false, focus: nil, confirm: nil, resume: nil, hushed: nil, behind: nil,
                     machine: nil, stop: nil, detach: nil, ignored_seen: nil, ignored_new: [],
                     drafts: {})
        super
      end

      def quit? = quit
      def restart? = restart
      def selected = entries.index { |e| e.run == selected_run }
      def selected_entry = selected && entries[selected]
      def shown_error = (error unless error == hushed)
      def draft = (drafts[form.run] if form && %i[answer reply].include?(form.kind))
      def runs_index = runs&.index { |r| r.run == runs_selected }
      def wants_poll? = (mode == :run && view.nil?) || (mode == :runs && runs.nil?)

      # Whether the bottom line can show what became of the waiting runs: it
      # is free, or still says the workflow was trusted.
      def wants_started?
        !(mode == :form || confirm || shown_error || (notice && !notice.start_with?(App::TRUSTED)))
      end

      def update(event)
        case event
        when App::Poll then poll(event).note_ignored(event.machine&.ignored)
        when App::Answered then answered(event.result)
        when App::Loaded then loaded(event)
        when App::Cleaned then with(clean: nil, notice: event.text)
        when App::Reviewed then reviewed(event)
        when App::Workflows then start_form(event)
        when App::Focused then with(focus: nil, notice: event.text)
        when App::Resumed then with(resume: nil, notice: event.text)
        when App::Detached then with(detach: nil, notice: event.text)
        when App::Stopped then with(stop: nil, notice: event.text)
        when App::Trusted
          said = event.refused || "#{App::TRUSTED} (#{event.digest[0, 12]})"
          with(trust: nil, untrusted: event.refused ? untrusted : nil, mode: :inbox, pager: nil, notice: said)
        when App::WaitingStarted then with(notice: event.text)
        when App::Resize then with(height: event.height, width: event.width, pager: pager&.clamp(event.height, event.width))
        when :quit then with(quit: true)
        when :ack then with(notice: nil, hushed: error)
        else
          return form_key(event) if mode == :form
          return confirm_key(event) if confirm

          app = notice ? with(notice: nil) : self
          return app.with(quit: true) if event == "q"
          return app.with(restart: true) if event == "R" && outdated

          app.send(:"#{mode}_key", event)
        end
      end

      protected

      def inbox_key(event)
        case event
        when :up then move(-1)
        when :down then move(1)
        when :enter then open
        when App::Pick
          return open if event.run == selected_run

          entries.any? { |e| e.run == event.run } ? with(selected_run: event.run) : self
        when "v" then selected_entry ? view_run(selected_run, from: :inbox) : self
        when "d" then selected_entry ? dismiss_form(selected_entry, from: :inbox) : self
        when "r" then with(mode: :runs, runs: nil)
        when "t" then untrusted ? with(review: App::Review.new(digest: untrusted)) : self
        when "n" then with(workflows: true)
        when "S" then stop_form
        when "D" then selected_entry&.terminal ? confirm_detach(selected_run) : self
        else self
        end
      end

      def runs_key(event)
        if event.is_a?(App::Pick)
          return runs_key(:enter) if event.run == runs_selected

          return runs&.any? { |r| r.run == event.run } ? with(runs_selected: event.run) : self
        end

        case event
        when :up, :down
          return self if runs.nil? || runs.empty?

          with(runs_selected: runs[(runs_index + (event == :up ? -1 : 1)).clamp(0, runs.size - 1)].run)
        when :enter
          row = runs&.find { |r| r.run == runs_selected }
          return confirm_resume(row.run, row.step, nil, age: row.age) if row&.state == :stale

          runs_selected ? view_run(runs_selected, from: :runs) : self
        when "v" then runs_selected ? view_run(runs_selected, from: :runs) : self
        when "c" then runs_selected ? with(clean: App::Clean.new(run: runs_selected)) : self
        when "n" then with(workflows: true)
        when "D" then runs&.find { |r| r.run == runs_selected }&.terminal ? confirm_detach(runs_selected) : self
        when :escape then with(mode: :inbox, runs: nil)
        else self
        end
      end

      def run_key(event)
        steps = view ? view.steps : []
        case event
        when :up then with(row: [row - 1, 0].max)
        when :down then with(row: [[row + 1, run_rows - 1].min, 0].max)
        when :enter
          return question_pager if view&.question && row == steps.size

          step = steps[row]
          return self unless step
          return with(notice: "#{step.step} has no result yet") unless step.ref

          with(load: App::Load.new(run: viewing, step: step.step, ref: step.ref))
        when "a" then answer_from_run
        when "r" then view&.header&.state == :stale ? confirm_resume(viewing, view.header.step, nil, age: 0) : self
        when "d" then dismiss_form(entries.find { |x| x.run == viewing }, from: :run)
        when "c" then with(clean: App::Clean.new(run: viewing))
        when "g" then focus_tab
        when "D" then view&.header&.terminal ? confirm_detach(viewing) : self
        when :escape then with(mode: run_from, viewing: nil, view: nil, row: 0, runs: run_from == :runs ? runs : nil)
        else self
        end
      end

      def pager_key(event)
        page = [pager.room(height, width), 1].max
        by = { up: -1, down: 1, page_up: -page, page_down: page, " " => page }
        case event
        when :escape then with(mode: pager.back, pager: nil)
        when :home, "g" then with(pager: pager.scroll(-pager.top, height, width))
        when "t" then pager.trust ? with(trust: pager.trust) : self
        when :end, "G" then with(pager: pager.scroll(Float::INFINITY, height, width))
        else by.key?(event) ? with(pager: pager.scroll(by[event], height, width)) : self
        end
      end

      def move(by)
        return self if entries.empty?

        with(selected_run: entries[(selected + by).clamp(0, entries.size - 1)].run)
      end

      def open
        e = selected_entry
        return self unless e

        case e.kind
        when :waiting, :asked then answer_form(e, from: :inbox)
        when :blocked then blocked_pager(e)
        when :stale then confirm_resume(e.run, e.step, e.last_event_at)
        when :paused then with(confirm: App::ConfirmResume.new(run: e.run, step: e.step, age: nil, paused_at: e.paused_at,
                                                               why: e.why))
        else self
        end
      end

      # A poll's ignored hook replies (nil: it could not tell): the new ones
      # are queued, and the oldest queued one becomes the notice when nothing
      # else would hide or overwrite it. The first poll's are all seen.
      def note_ignored(replies)
        fresh = ignored_seen && replies ? replies - ignored_seen : []
        seen = replies ? [*ignored_seen, *replies].uniq : ignored_seen
        queue = [*ignored_new, *fresh]
        busy = notice || confirm || shown_error || mode == :form
        return with(ignored_seen: seen, ignored_new: queue) if busy || queue.empty?

        with(ignored_seen: seen, ignored_new: queue.drop(1), notice: ignored_notice(queue.first))
      end

      private

      # No author: a remote item that was deleted.
      def ignored_notice(i)
        i["author"] ? "ignored: #{i["author"]} on #{i["run"]} (#{i["why"]})" : "#{i["run"]}: #{i["why"]}"
      end

      # Enter on a stale run asks first (y/n); y asks the loop to resume it.
      def confirm_resume(run, step, last_event_at, age: nil)
        age ||= now && last_event_at ? [(now - Time.iso8601(last_event_at)).to_i, 0].max : 0
        with(confirm: App::ConfirmResume.new(run: run, step: step, age: age))
      end

      # D on a run a terminal holds asks first (y/n); y asks the loop to detach it.
      def confirm_detach(run) = with(confirm: App::ConfirmDetach.new(run: run))

      def confirm_key(event)
        case event
        when "y"
          return with(detach: App::Detach.new(run: confirm.run), confirm: nil) if confirm.is_a?(App::ConfirmDetach)

          with(resume: App::Resume.new(run: confirm.run, paused: confirm.paused?), confirm: nil)
        when "n", :escape then with(confirm: nil)
        else self
        end
      end

      def view_run(run, from:)
        with(mode: :run, viewing: run, view: nil, row: 0, run_from: from)
      end

      # Step rows, then the question's row when the run has one.
      def run_rows = (view ? view.steps.size : 0) + (view&.question ? 1 : 0)

      def question_pager
        q = view.question
        with(mode: :pager, pager: App::Pager.new(title: "#{viewing}  #{q.step}  question", text: Views::Run.question_text(q)))
      end

      def blocked_pager(e)
        return with(notice: "#{e.run} is blocked (#{e.reason}); see wf show #{e.run}") if e.text.to_s.empty?

        with(mode: :pager, pager: App::Pager.new(title: "#{e.run}  #{e.step}  blocked: #{e.reason}", text: e.text,
                                                 back: :inbox))
      end

      def form_pager
        what = form.kind == :dismiss ? "blocked: #{form.reason}" : "question"
        with(mode: :pager, pager: App::Pager.new(title: "#{form.run}  #{form.step}  #{what}", text: form.shown,
                                                 back: :form))
      end

      # g: the selected step's agent's tab, from the run's sessions. A human
      # or script step, or a role with no session, has none.
      def focus_tab
        step = view&.steps&.[](row)
        return self unless step

        role = step.by
        session = view.sessions.find { |x| x.role == role } if role && !step.human && !role.start_with?("script")
        return with(notice: "no tab for #{step.step}") unless session&.window

        with(focus: App::Focus.new(tab: session.window, pane: session.pane, run: viewing, role: role))
      end

      def answer_from_run
        e = entries.find { |x| x.run == viewing && %i[waiting asked].include?(x.kind) }
        return with(notice: "#{viewing} is not waiting for an answer") unless e

        answer_form(e, from: :run)
      end

      # The start form (n): the workflows as its exits, the request as its
      # text. Untrusted refuses it; a load error is its message.
      def start_form(event)
        return with(workflows: false, notice: "workflow.rb not trusted; t reviews") if event.untrusted

        with(workflows: false, mode: :form, text: "",
             form: App::Form.new(run: nil, step: nil, question: "the request (named inputs first, one per line: --input name=value)", exits: Array(event.names), from: mode,
                                 kind: :start, message: event.error, inputs: event.inputs))
      end

      # S: the stop form, one line (the why); enter stops every run on the
      # machine. While a stop is under way it says so instead.
      def stop_form
        return with(notice: "already stopping#{" (#{machine.why})" if machine.why}") if machine&.stopping

        with(mode: :form, text: "", form: App::Form.new(run: nil, step: nil, question: "", exits: [], from: :inbox,
                                                        kind: :stop))
      end

      def stop_submit
        why = text.strip
        with(stop: App::Stop.new(why: why.empty? ? nil : why), mode: form.from, form: nil, text: "")
      end

      # The dismiss form: the blocked text as its question, no exits, and a
      # note that may be empty.
      def dismiss_form(e, from:)
        return with(notice: "only a blocked run can be dismissed") unless e&.kind == :blocked

        with(mode: :form, text: "", form: App::Form.new(run: e.run, step: e.step, question: e.text.to_s, exits: [],
                                                        from: from, kind: :dismiss, reason: e.reason))
      end

      def answer_form(e, from:)
        if e.read_only
          return with(notice: "#{e.run} is read-only here: it is bound to key #{e.bound_key_id}, not yours")
        end

        kind = e.kind == :asked ? :reply : :answer
        with(mode: :form, text: "", form: App::Form.new(run: e.run, step: e.step, question: e.question.to_s,
                                                        exits: Array(e.exits), from: from, kind: kind, role: e.role,
                                                        options: kind == :reply ? e.options.to_a : [],
                                                        opened_by: e.opened_by))
      end

      def form_key(event)
        return self if submit
        return field_key(event) if form.in_field?

        case event
        when :escape then with(mode: form.from, form: nil, text: "", drafts: drafts_kept)
        when :restore then draft ? bring_back : self
        when :tab, :right then with(form: form.pick(1))
        when :left then with(form: form.pick(-1))
        when :up then with(form: form.move(-1))
        when App::Choose then with(form: form.with(choice: event.index.clamp(0, [form.choices.size - 1, 0].max)))
        when :enter then form.kind == :stop ? stop_submit : with(text: "#{text}\n")
        when :backspace then with(text: text[0...-1])
        when :open then form_pager
        when :submit
          return start_submit if form.kind == :start
          return stop_submit if form.kind == :stop
          return with(form: form.with(message: App::OTHER_EMPTY)) if form.other? && text.strip.empty?

          with(submit: App::Submit.new(run: form.run, exit: form.exit, text: text, kind: form.kind, pick: form.picked,
                                       opened_by: form.opened_by))
        when String then with(text: text + event)
        else self
        end
      end

      # The drafts as Esc leaves them: a stale form's text is its run's.
      def drafts_kept
        form.stale && !text.strip.empty? ? drafts.merge(form.run => text) : drafts
      end

      # The draft goes under anything already typed, and is text like any other.
      def bring_back
        typed = text.empty? || text.end_with?("\n") ? text : "#{text}\n"
        with(text: typed + draft, drafts: drafts.except(form.run))
      end

      # A key while a start form's input field has the focus: typing edits
      # that field, enter and down go to the next one (the request after the
      # last), up to the one before. The rest is as in the request.
      def field_key(event)
        name = form.fields[form.field]
        case event
        when String then with(form: form.type(name, form.values[name].to_s + event))
        when :backspace then with(form: form.type(name, form.values[name].to_s[0...-1]))
        when :enter, :down then with(form: form.move(1))
        when :up then with(form: form.move(-1))
        else with(form: form.with(field: form.fields.size)).send(:form_key, event).then { |a| refocus(a, name) }
        end
      end

      # field_key lends other keys to the request; the focus stays put
      # unless the key changed the workflow (pick resets it).
      def refocus(app, name)
        return app unless app.form && app.form.exit == form.exit

        app.with(form: app.form.with(field: form.fields.index(name)))
      end

      def start_submit
        return with(form: form.with(message: form.message || "workflow.rb declares no workflow")) if form.exits.empty?

        blank = form.fields.select { |n| form.values[n].to_s.strip.empty? }
        unless blank.empty?
          said = blank.size == 1 ? "#{blank.first} is required" : "#{blank[0...-1].join(", ")} and #{blank.last} are required"
          return with(form: form.with(message: said))
        end
        return with(form: form.with(message: "the request is empty")) if text.strip.empty?

        lines = form.fields.map { |n| "#{RunInputs::FLAG} #{n}=#{form.values[n].strip}\n" }.join
        with(submit: App::Submit.new(run: nil, exit: form.exit, text: lines + text, kind: :start))
      end

      def answered(result)
        if [Actions::Answer::Ok, Actions::Reply::Ok, Actions::Dismiss::Ok, StartRun::Ok].any? { |ok| result.is_a?(ok) }
          notice = case submit&.kind
                   when :reply then "replied #{submit.run}"
                   when :dismiss then "dismissed #{submit.run}"
                   when :start
                     result.run ? "#{result.run} started in the daemon" : "started wf run #{result.workflow} in #{result.word} #{result.tab}"
                   else "answered #{submit&.run}: #{submit&.exit}"
                   end
          with(mode: form&.from || :inbox, notice: notice, form: nil, submit: nil, text: "")
        else
          stale = result.respond_to?(:stale) && result.stale
          with(submit: nil, form: form&.with(message: result.message, stale: form.stale || stale))
        end
      end

      # The trust pager. notice: why it was reopened (it changed meanwhile).
      def reviewed(event)
        pager = App::Pager.new(title: "workflow.rb  #{event.digest[0, 12]}", text: event.text, back: :inbox,
                               trust: App::TrustIt.new(digest: event.digest, note: event.note))
        with(review: nil, trust: nil, mode: :pager, pager: pager, notice: event.notice)
      end

      def loaded(event)
        return self unless load && load.ref == event.ref
        return with(load: nil, notice: event.error) if event.error

        with(load: nil, mode: :pager, pager: App::Pager.new(title: "#{load.run}  #{load.step}", text: event.text.to_s))
      end

      def poll(event)
        app = event.outdated && !outdated ? with(outdated: true) : self
        app = app.with(hushed: nil) unless event.error
        app = app.with(untrusted: event.untrusted) unless app.untrusted == event.untrusted
        app = app.with(behind: event.behind) unless app.behind == event.behind
        app = app.with(machine: event.machine) unless app.machine == event.machine
        if event.view && event.view.header.run == viewing
          app = app.with(view: event.view, row: row.clamp(0, [event.view.steps.size - 1, 0].max))
        end
        app = app.with(runs: event.runs, runs_selected: follow_runs(event.runs)) if event.runs && mode == :runs
        return app.with(now: event.now, error: event.error) unless event.entries

        app.with(entries: event.entries, now: event.now, error: event.error, selected_run: follow(event.entries),
                 live: event.live)
      end

      def follow_runs(fresh)
        ids = fresh.map(&:run)
        ids.include?(runs_selected) ? runs_selected : ids.first
      end

      def follow(fresh)
        runs = fresh.map(&:run)
        return selected_run if runs.include?(selected_run)

        old = entries.map(&:run)
        after = selected ? old.drop(selected + 1) : old
        after.find { |r| runs.include?(r) } || (selected ? runs.last : runs.first)
      end
    end

    App::TRUSTED = "trusted workflow.rb"

    # What the store returned. entries nil: the poll failed (error says why).
    # view and runs are polled only when the App shows them; nil keeps what
    # it has.
    # live: how many runs some runner holds.
    # outdated: the code on disk is newer than the code running.
    # untrusted: workflow.rb's digest when it is not trusted.
    # behind: workflow.rb's wf_version when wf migrate has steps past it.
    # machine: what the daemon and the stop request say (App::Machine), nil
    # when the loop has no way to ask.
    App::Poll = Data.define(:entries, :now, :error, :view, :runs, :live, :outdated, :untrusted, :behind, :machine) do
      def initialize(entries:, now:, error: nil, view: nil, runs: nil, live: 0, outdated: false, untrusted: nil,
                     behind: nil, machine: nil) = super
    end

    # The machine's daemon, for the top line (cycle daemon 13). stopping: a
    # stop request is set (why: its why, or nil); to_pause: the live runs on
    # the machine still to pause; version: the daemon's wf when it is not
    # this one's, else nil; held: the [root, run] pairs the daemon holds
    # (empty when it is not running), which tell the views which live runs a
    # terminal holds (Views.in_terminal?), or nil when not asked or not
    # answered. hooks_failing: the names of the inbox hooks that are failing;
    # ignored: the replies the hooks' states say wf ignored ([{key, author,
    # why, at, run}], string keys; run: as the inbox names it), oldest first,
    # nil when the config could not be read.
    App::Machine = Data.define(:stopping, :why, :to_pause, :version, :held, :hooks_failing, :ignored) do
      def initialize(stopping: false, why: nil, to_pause: 0, version: nil, held: nil, hooks_failing: [], ignored: []) =
        super
    end

    # The reply picker's last choice: an answer outside the options.
    App::OTHER = "other"
    # A reply with other picked and nothing typed is refused in the form.
    App::OTHER_EMPTY = "other needs your answer; type it, or pick an option"

    # The answer form's fixed part; the text being typed is App#text. from:
    # the mode Esc and an Ok go back to.
    # kind: :answer (an owner step, with exits) or :reply (a question, none).
    # A start form's inputs: workflow name => the inputs it declares, each
    # a field (values: name => text, kept by name across workflows) above the
    # request. field: the focused one; fields.size is the request.
    # A reply's options: the question's [{label:, description:}], [] for a
    # plain question. With options, its picker's choices are their labels
    # and then other (an answer outside them); choice 0, the first option, is
    # picked when it opens. An option is never an exit: exit stays nil.
    # opened_by: the inbox entry's, so that what is submitted answers only
    # what the owner was shown when the form opened, however long ago.
    # stale: a submit was refused because that is over; Esc keeps the text as
    # its run's draft (App#drafts).
    App::Form = Data.define(:run, :step, :question, :exits, :choice, :message, :from, :kind, :role, :reason,
                            :inputs, :values, :field, :options, :opened_by, :stale) do
      def initialize(run:, step:, question:, exits:, choice: 0, message: nil, from: :inbox, kind: :answer, role: nil,
                     reason: nil, inputs: {}, values: {}, field: 0, options: [], opened_by: nil,
                     stale: false) = super

      def exit = exits[choice]
      def options? = !options.empty?
      def choices = options? ? [*options.map { |o| o[:label] }, App::OTHER] : exits
      def picked = options[choice]&.[](:label)
      def other? = options? && picked.nil?

      # The question as the form shows it: with options, each under it as
      # "  label — description" (unnumbered: the picker picks, not a number).
      def shown
        return question unless options?

        lines = options.map { |o| "  #{o[:label]}#{" — #{o[:description]}" if o[:description]}" }
        [question.chomp, *lines].join("\n")
      end
      def pick(by) = choices.empty? ? self : with(choice: (choice + by) % choices.size, field: 0)
      def fields = inputs.fetch(exit, [])
      def in_field? = field < fields.size
      def move(by) = with(field: (field + by).clamp(0, fields.size))
      def type(name, value) = with(values: values.merge(name => value))
    end

    # A blob in the pager. top: the first visible line of the text wrapped at
    # the screen width. CHROME: the rows that are not the blob or its button
    # bar (the header, a gap and the title); the bar takes as many rows as it
    # wraps onto. back: the mode Esc returns to.
    # trust: the TrustIt t asks for, on the trust pager only.
    App::Pager = Data.define(:title, :text, :top, :back, :trust) do
      def initialize(title:, text:, top: 0, back: :run, trust: nil) = super

      def room(height, width)
        bar = Buttons.rows(trust ? Buttons::TRUST : Buttons::PAGER, width)
        [height - App::Pager::CHROME - bar.size, 0].max
      end

      def lines(width) = Text.wrap(Text.expand_tabs(text), width)
      def last_top(height, width) = [lines(width).size - room(height, width), 0].max

      def scroll(by, height, width)
        with(top: (top + by).clamp(0, last_top(height, width)).to_i)
      end

      def clamp(height, width) = scroll(0, height, width)
    end
    App::Pager::CHROME = 3

    # What the owner asked to answer; the loop hands it to Actions::Answer,
    # or to Actions::Reply when kind is :reply.
    # pick: the option a reply picked (its label), nil for a plain reply or
    # other.
    # opened_by: the form's (the visit or the question the answer is for).
    App::Submit = Data.define(:run, :exit, :text, :kind, :pick, :opened_by) do
      def initialize(run:, exit:, text:, kind: :answer, pick: nil, opened_by: nil) = super
    end
    # What Actions::Answer or Actions::Reply returned: Ok or Rejected.
    App::Answered = Data.define(:result)
    # A blob the App wants the loop to read, and what the loop read.
    App::Load = Data.define(:run, :step, :ref)
    App::Loaded = Data.define(:ref, :text, :error) do
      def initialize(ref:, text: nil, error: nil) = super
    end
    App::Resize = Data.define(:height, :width)
    # A tap on an inbox or runs-list entry (Frame.tap): it selects that run,
    # or opens it (as enter does) when it is already selected.
    App::Pick = Data.define(:run)
    # A tap on one of the form's exits (or workflows): it picks that one.
    App::Choose = Data.define(:index)
    # A run the owner asked to clean (c), and the one line the clean printed.
    App::Clean = Data.define(:run)
    App::Cleaned = Data.define(:text)
    # t on the inbox while untrusted asks for a Review of that digest; the
    # loop reads it as Reviewed (the pager's text, and the trust record's
    # note). t in that pager asks to TrustIt; the loop answers Trusted, or
    # Reviewed again with a notice when workflow.rb changed meanwhile.
    # n asks for the workflows (App#workflows); the loop loads workflow.rb
    # as `wf run` does and answers Workflows: the names in file order,
    # untrusted, or a load error.
    # inputs: workflow name => the inputs it declares (workflow inputs:).
    App::Workflows = Data.define(:names, :error, :untrusted, :inputs) do
      def initialize(names:, error:, untrusted: false, inputs: {}) = super
    end
    # g asks to Focus an agent's tab; the loop answers Focused, with why not
    # (its window is closed, or the mux's error) or nil. run: the run viewed,
    # whose recorded mux g goes through.
    App::Focus = Data.define(:tab, :pane, :run, :role)
    App::Focused = Data.define(:text)
    # Enter on a stale run asks to resume it (y/n). y sets App::Resume; the
    # loop starts `wf resume <run>` in its own tab and answers Resumed with
    # the notice (the tab, or why not).
    # A paused run's (paused_at set) asks with when and why it paused, and
    # its y resumes it in the daemon (paused: true).
    App::ConfirmResume = Data.define(:run, :step, :age, :paused_at, :why) do
      def initialize(run:, step:, age:, paused_at: nil, why: nil) = super
      def paused? = !paused_at.nil?
    end
    App::Resume = Data.define(:run, :paused) do
      def initialize(run:, paused: false) = super
    end
    App::Resumed = Data.define(:text)
    # D on a run a terminal holds asks to detach it (y/n). y sets App::Detach;
    # the loop runs `wf detach <run>` and answers Detached with its line (the
    # run moved, it moves after a script, or why not).
    App::ConfirmDetach = Data.define(:run)
    App::Detach = Data.define(:run)
    App::Detached = Data.define(:text)
    # S's form submitted asks the loop to Stop every run (no wait, no kill);
    # the loop answers Stopped with the notice.
    App::Stop = Data.define(:why)
    App::Stopped = Data.define(:text)
    App::Review = Data.define(:digest)
    App::Reviewed = Data.define(:digest, :text, :note, :notice) do
      def initialize(digest:, text:, note:, notice: nil) = super
    end
    App::TrustIt = Data.define(:digest, :note)
    # refused: why nothing was trusted after all (workflow.rb is gone).
    App::Trusted = Data.define(:digest, :refused) do
      def initialize(digest:, refused: nil) = super
    end
    # The notice of which waiting runs trusting started (WaitingRuns), once
    # the loop has one and the App wants_started?.
    App::WaitingStarted = Data.define(:text)
  end
end
