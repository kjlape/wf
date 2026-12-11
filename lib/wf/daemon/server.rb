# frozen_string_literal: true

require "json"

module Wf
  class Daemon
    # The control channel (cycle daemon D3): one JSON request per
    # connection, one JSON answer, each connection in its own thread. Ops are
    # registered in OPS by lib/wf/daemon/ops/*.rb, one file each, as
    # `OPS["<op>"] = ->(daemon, request) { answer_hash }`.
    class Server
      OPS = {}
      # Ops refused while a graceful stop is under way (09).
      REFUSED_WHILE_STOPPING = %w[start start_waiting resume].freeze
      # How long the loop waits for a connection before its per-tick work;
      # a wake (#stop, #request_stop, a child's exit: ChildWake) ends the
      # wait early.
      TICK = 1
      MAX_REQUEST = 1024 * 1024

      def initialize(daemon, socket, wake)
        @daemon = daemon
        @socket = socket
        @wake = wake
      end

      # Until the daemon stops, or a graceful stop has no child left: accept,
      # and once a TICK do the per-tick work. Answers being written are let
      # finish (the stop op's own among them).
      def serve
        threads = []
        until @daemon.stopping? || @daemon.drained?
          ready, = IO.select([@socket, @wake], nil, nil, TICK)
          drain_wake if ready&.include?(@wake)
          tick
          next unless ready&.include?(@socket)

          conn = @socket.accept_nonblock(exception: false)
          threads = threads.select(&:alive?) << Thread.new(conn) { |c| handle(c) } unless conn == :wait_readable
        end
        threads.each { |t| t.join(2) }
      end

      # Reads the wake bytes (#stop, #request_stop, ChildWake) so the next
      # select waits again: left unread, they make it return at once on
      # every pass.
      def drain_wake
        loop { break unless @wake.read_nonblock(64, exception: false).is_a?(String) }
      end

      # Per-tick work: settle the children that exited (05).
      def tick
        @daemon.children.reap
      end

      def handle(conn)
        conn.write("#{JSON.generate(answer(conn.gets("\n", MAX_REQUEST)))}\n")
      rescue IOError, SystemCallError
        nil # the client went away; nothing to tell it
      ensure
        conn.close
      end

      def answer(line)
        request = JSON.parse(line.to_s)
        raise JSON::ParserError unless request.is_a?(Hash)

        return refuse(@daemon.stopping_error) if @daemon.stop_request && REFUSED_WHILE_STOPPING.include?(request["op"])
        op = OPS[request["op"]] or return refuse("unknown op #{request["op"]}")
        op.call(@daemon, request)
      rescue JSON::ParserError
        refuse("bad request: not one JSON object on a line")
      rescue StandardError => e
        refuse("#{request["op"]}: #{e.message}")
      end

      def refuse(why) = { "ok" => false, "error" => why }
    end
  end
end
