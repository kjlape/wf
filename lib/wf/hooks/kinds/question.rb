# frozen_string_literal: true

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
        # project on the machine (pitch: asked entries only).
        def outgoing
          each_project do |store, project, runs|
            workflows = runs.to_h { |run, _, s, _| [run, s.workflow] }
            Views.asked_of_owner(store, runs).select { |a| a.bound_key_id == @key.key_id }.map do |a|
              key = "#{a.run}:#{a.seq}@#{project}"
              question = { key: key, project: project, run: a.run, seq: a.seq, workflow: workflows[a.run],
                           step: a.step, role: a.role, text: a.question.scrub, options: a.options, asked_at: a.asked_at }
              Outgoing.new(root: store.root, key: key, body: { question: question })
            end
          end
        end

        def sent?(outgoing, items) = out_already?(outgoing, items)
        def follow(items) = follow_roots(items, "question.asked")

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
      end
    end
  end
end
