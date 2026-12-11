# frozen_string_literal: true

require_relative "../../store"
require_relative "../../stores"
require_relative "../../projects"
require_relative "../../signatures"
require_relative "../../actions/reply"
require_relative "../../views/support"
require_relative "../answers"
require_relative "../outcome"

module Wf
  module Hooks
    module Kinds
      # An agent's open question to the owner. Its key is
      # <run>:<seq>@<project>, seq its question.asked event's; its answer is
      # recorded with Actions::Reply as the owner's, signed with the owner key.
      class Question < Kind
        NAME = "question"
        ANSWERED = "the question was already answered"
        CLOSED = "the question was already closed"

        def name = NAME
        def sends = "questions"
        def protocol = 1

        # Every live run's open question bound to the owner key, in every
        # project on the machine (pitch: asked entries only). A project wf
        # can't read has none.
        def outgoing
          stores = Stores.machine(env: @env, clock: @clock)
          stores.roots.flat_map do |r|
            project = stores.label_of(r)
            runs = live_runs(r.store, project)
            workflows = runs.to_h { |run, _, s, _| [run, s.workflow] }
            Views.asked_of_owner(r.store, runs).select { |a| a.bound_key_id == @key.key_id }.map do |a|
              key = "#{a.run}:#{a.seq}@#{project}"
              question = { key: key, project: project, run: a.run, seq: a.seq, workflow: workflows[a.run],
                           step: a.step, role: a.role, text: a.question.scrub, options: a.options, asked_at: a.asked_at }
              Outgoing.new(root: r.store.root, key: key, body: { question: question })
            end
          rescue SystemCallError
            []
          end
        end

        # Under its key or (should a duplicate project name renumber its label,
        # or the root be listed by another of its paths) its root and
        # <run>:<seq>.
        def sent?(outgoing, items)
          items.key?(outgoing.key) || items.any? do |key, item|
            id_of(key) == id_of(outgoing.key) && Projects.same_root?(item["root"], outgoing.root)
          end
        end

        # An item keeps the path its project's root was listed under when it
        # went out. A root can have two (a state directory mounted twice,
        # Projects.same_root?), and that one may be gone: an item whose run has
        # no log there takes the path of the one listed root, its directory of
        # the same name, whose run asked that question. Without it the question
        # could go out again under the other path, and its answer be lost.
        def follow(items)
          roots = nil
          items.each do |key, item|
            next if item["closed_at"] || File.exist?(store_of(item).events_path(run_of(key)))

            roots ||= Stores.machine(env: @env, clock: @clock).roots
            found = roots.select do |r|
              File.basename(r.store.root) == File.basename(item["root"]) && asked_in?(r.store, key)
            end
            item["root"] = found.first.store.root if found.one?
          end
        end

        # Nil too for a question neither open nor the last one closed (its log
        # is gone, or it ended a while ago): that is left for #ended.
        def open(key, item)
          projected = Signatures.project(store_of(item).events(run_of(key)))
          question = [projected.question, projected.closed_question].compact.find { |q| q[:id] == id_of(key) } or return

          Target.new(open: projected.question.equal?(question) && !question[:answer_seq],
                     options: question[:options].size, about: question)
        rescue StandardError
          nil # the run's log can't be read now; the next pass tries again
        end

        def decide(signals, target, held:)
          Answers.decide(signals, whitelist: @hook.whitelist, options: target.options, held: held)
        end

        # Held while the run isn't live (O4). A refusal is its first line,
        # unless the run just stopped.
        def record(key, item, said, _reading)
          store = store_of(item)
          run = run_of(key)
          return :hold unless store.live?(run)

          result = Actions::Reply.call(store: store, run: run, text: said["text"], key: @key, pick: said["pick"],
                                       via: said["via"], question: id_of(key))
          return :recorded unless result.is_a?(Actions::Reply::Rejected)

          store.live?(run) ? result.message.lines.first.strip : :hold
        rescue Store::Error, SystemCallError
          nil # the run's store can't be read now; the next pass tries again
        end

        # Not for the answer this hook recorded, still reported by the service.
        def late(_key, target, answer)
          via = target.about[:via] || {}
          return if [via[:hook], via[:author]] == [@hook.name, answer[:author]]

          target.about[:answer_seq] ? ANSWERED : CLOSED
        end

        # Nil too when the run's log can't be read now; the next pass tries
        # again.
        def ended(key, item)
          store = store_of(item)
          Outcome.for(store.events(run_of(key)), id_of(key), hook: @hook.name, blob: store.method(:blob))
        rescue StandardError
          nil
        end

        private

        # <run>:<seq>, and <run>.
        def id_of(key) = key.split("@", 2).first
        def run_of(key) = id_of(key).split(":", 2).first

        def store_of(item) = Store.new(item["root"], clock: @clock)

        # Whether the question is in its run's log in store.
        def asked_in?(store, key)
          store.events(run_of(key)).any? { |e| e["id"] == id_of(key) && e["type"] == "question.asked" }
        rescue StandardError
          false # can't be read now; the next pass tries again
        end

        # The live runs as Views.load_runs loads them, without those whose log
        # can't be read: such a run's question is not forwarded.
        def live_runs(store, project)
          store.live_runs.filter_map do |run|
            Views.load_run(store, run)
          rescue StandardError => e
            @refuse.("#{run}@#{project}", "cannot read run #{run}: #{Hooks.reason(e)}")
            nil
          end
        end
      end
    end
  end
end
