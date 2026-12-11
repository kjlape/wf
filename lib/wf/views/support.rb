# frozen_string_literal: true

require "set"
require_relative "../projection"
require_relative "../signatures"
require_relative "../store"

module Wf
  module Views
    module_function

    # The runs some runner holds the lock for and that are running in their
    # log. runs: [[run, projection, started_at]]. Any other running run lost
    # its runner without a run.ended, and is stale.
    def live_runs(store, runs)
      live = store.live_runs
      runs.filter_map { |run, s, _| run if s.running? && live.include?(run) }.to_set
    end

    # A live run (one live_runs lists) that the daemon does not hold is held
    # by a terminal. held: the [root, run] pairs the daemon holds (its status's
    # held; empty when it is not running), or nil when it could not be asked,
    # which marks nothing. store: a Store, or Stores (a run id is routed).
    def in_terminal?(store, run, held)
      return false unless held

      root, local = store.respond_to?(:route) ? store.route(run).then { |st, r| [st.root, r] } : [store.root, run]
      !held.include?([root, local])
    end

    # A run waiting on the owner: live, with an open owner turn that has no
    # report yet. turn: the id of the runner's turn.started, which is this
    # visit's to the step (Actions::Answer's turn:); opened_at: its time.
    Waiting = Struct.new(:run, :step, :exits, :question, :bound_key_id, :opened_at, :turn, keyword_init: true)

    # Every run waiting on the owner, newest run first. The inbox's waiting
    # entries and `wf answer` without --run both come from here. runs:
    # [[run, events, projection, started_at]], as the inbox loads them.
    def waiting_on_owner(store, runs = load_runs(store))
      live = live_runs(store, runs.map { |run, _, s, ts| [run, s, ts] })
      runs.sort_by { |run, _, _, ts| [ts, run] }.reverse.filter_map do |run, events, s, _|
        next unless live.include?(run) && waiting?(s)

        opened = events.reverse_each.find { |e| e["author"] == Projection::RUNNER && e["type"] == "turn.started" }
        Waiting.new(run: run, step: s.step, exits: s.exits, question: blob_text(store, opened&.dig("payload", "prompt_ref")),
                    bound_key_id: s.principals[Projection::OWNER], opened_at: opened&.fetch("ts"), turn: opened&.fetch("id"))
      end
    end

    # A run with a question for the owner: live, with an open question that
    # has no answer yet. A question answered but not yet delivered needs
    # nothing more from the owner.
    # id: the question's (Actions::Reply's question:).
    # options: the agent's [{label:, description:}], [] for none.
    Asked = Struct.new(:run, :step, :role, :question, :bound_key_id, :asked_at, :seq, :id, :options, keyword_init: true)

    # Every live run with an open, unanswered question, newest run first. The
    # inbox's asked entries and `wf reply` without --run both come from here.
    def asked_of_owner(store, runs = load_runs(store))
      live = live_runs(store, runs.map { |run, _, s, ts| [run, s, ts] })
      runs.sort_by { |run, _, _, ts| [ts, run] }.reverse.filter_map do |run, events, s, _|
        q = s.question
        next unless live.include?(run) && q && !q[:answer_ref] && !q[:delivered]

        Asked.new(run: run, step: q[:step], role: q[:role], question: blob_text(store, q[:text_ref]),
                  bound_key_id: s.principals[Projection::OWNER], seq: q[:seq], id: q[:id],
                  options: q[:options],
                  asked_at: events.find { |e| e["seq"] == q[:seq] }&.fetch("ts"))
      end
    end

    def waiting?(s)
      s.running? && s.turn_open && s.turn_role == Projection::OWNER && s.principals.key?(Projection::OWNER) && !s.report
    end

    # [[run, events, projection, started_at]] for every run in the store.
    def load_runs(store)
      store.runs.map { |run| load_run(store, run) }
    end

    def load_run(store, run)
      events = store.events(run)
      [run, events, Signatures.project(events), events.first&.fetch("ts", nil).to_s]
    end

    # One bad ref must not hide the rest of a view.
    def blob_text(store, ref)
      ref && store.blob(ref)
    rescue Store::Error
      "(blob #{ref} missing)"
    end

    # The run's open question, as `wf show` and `wf status` print it, or nil.
    def asked(store, question)
      return unless question

      text = blob_text(store, question[:text_ref]).to_s.lines.first.to_s.strip
      state = if question[:delivered] then ", delivered"
              elsif question[:answer_ref] then ", answered, not yet delivered"
              end
      picked = (p = picked(question)) && ", picked: #{p}"
      via = (v = via(question[:via])) && ", via #{v}"
      "asked:    #{question[:role]}: #{text} (##{question[:seq]})#{state}#{picked}#{via}"
    end

    # Which hook and which remote person gave the answer (cycle inbox-hooks
    # 04): "github (octocat)", or nil for an answer given in wf.
    def via(via) = via && "#{via[:hook]} (#{via[:author]})"

    # What the owner's answer picked (cycle structured-questions 02): the
    # option's label, "other" for a plain answer to a question with options,
    # or nil (not answered, or a question without options).
    def picked(question)
      return unless question[:answer_ref] && question[:options].to_a.any?

      question[:pick] || "other"
    end

    # A question's options, numbered from 1, one line each: "1. Spaces — why"
    # (cycle structured-questions 01). The inbox, `wf show` and the pager
    # indent them.
    def option_lines(options)
      options.each.with_index(1).map { |o, n| "#{n}. #{o[:label]}#{" — #{o[:description]}" if o[:description]}" }
    end

    # A blocked reason as the header and `wf status` print it: a halt adds the
    # workflow's message.
    def blocked(reason, halt_message) = halt_message ? "#{reason}: #{halt_message}" : reason.to_s

    # Seconds as the largest whole unit: 45s, 4m, 2h, 3d.
    def age(seconds)
      [[86_400, "d"], [3600, "h"], [60, "m"]].each { |n, unit| return "#{seconds / n}#{unit}" if seconds >= n }
      "#{seconds}s"
    end
  end
end
