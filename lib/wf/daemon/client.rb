# frozen_string_literal: true

require "json"
require "socket"
require "io/wait"

module Wf
  class Daemon
    # Speaks the control channel (D3) from any wf command.
    module Client
      # There is no daemon to answer.
      class Down < StandardError; end
      # There was none to send the request to.
      class NotRunning < Down; end

      module_function

      # The daemon's lock is held and it answers status within 2 s.
      def running?(env)
        Daemon.lock_held?(Paths.new(env).lock) && request(env, { "op" => "status" }, timeout: 2)["ok"] == true
      rescue Down
        false
      end

      # One request, one answer (a Hash). Raises Down when no daemon answers.
      def request(env, request, timeout: 60)
        sock = connect(Paths.new(env).socket)
        sock.write("#{JSON.generate(request)}\n")
        raise Down, "wf: the daemon did not answer within #{timeout} s" unless sock.wait_readable(timeout)

        line = sock.gets or raise Down, "wf: the daemon closed the connection without an answer"
        JSON.parse(line)
      rescue IOError, SystemCallError, JSON::ParserError => e
        raise Down, "wf: the daemon did not answer (#{e.message})"
      ensure
        sock&.close
      end

      def connect(path)
        UNIXSocket.new(path)
      rescue SystemCallError, ArgumentError
        raise NotRunning, "wf: the daemon is not running"
      end
    end
  end
end
