# frozen_string_literal: true

require "test_helper"
require "support/acceptance"
require "wf/tui"

# The MVP end to end: AT-7's run, with no scripted owner, answered from
# `wf tui`'s real loop (Input over a pipe of key bytes, App, Frame, and the
# Painter writing to a StringIO) with scripted keys. The owner events must be
# exactly AT-7's.
#
# The runner and the TUI share one process and one fake clock. The TUI loop
# runs in a Fiber; on every runner tick it is resumed for one turn of its loop
# (it yields where it would wait for a key). tty-* has no screen to read back,
# so Frame.build's lines are the screen under test: after each turn, when the
# frame shows what the next stage expects, that stage's keys go into the pipe.
class TuiEndToEndTest < Minitest::Test
  include CheckEvents

  AT7 = File.expand_path("../acceptance/007-owner-sends-it-back", __dir__)
  SIZE = [24, 120].freeze
  WAITING = "> waiting  r-0001  approve"

  # The real Input, but where the loop would block waiting for a key it hands
  # control back to the runner first. Keys already in the pipe are read at once.
  class TickInput
    def initialize(input) = @input = input

    def next_event(_timeout)
      Fiber.yield
      @input.next_event(0)
    end
  end

  # The real Painter on a StringIO, remembering the frame it last painted.
  class Screen < Wf::Tui::Painter
    attr_reader :frame, :frames

    def initialize(out)
      super
      @frames = []
    end

    def size = SIZE

    def paint(lines)
      @frame = lines.map(&:rstrip)
      @frames << @frame
      super
    end
  end

  # [what the frame must show, the keys to send when it does]
  def stages
    [
      [->(f) { f.any? { |l| l.start_with?(WAITING) && l.include?("Ship it, or send it back?") } }, "\r"],
      [->(f) { f.include?("answer  r-0001  approve") && f.include?("exit:  [approve]  changes   blocked") }, "\t"],
      [->(f) { f.include?("exit:   approve  [changes]  blocked") }, "Rename copyBtn to copyButton."],
      [->(f) { f.include?("Rename copyBtn to copyButton._") }, "\x13"],
      # The bounce: the answer is recorded, the entry goes away while dev builds again.
      [->(f) { f.include?("  nothing needs you") && f.last == "answered r-0001: changes" }, ""],
      [->(f) { f.any? { |l| l.start_with?(WAITING) } }, "\r"],
      [->(f) { f.include?("exit:  [approve]  changes   blocked") }, "Ship it."],
      [->(f) { f.include?("Ship it._") }, "\x13"],
      [->(f) { f.include?("  nothing needs you") && f.last == "answered r-0001: approve" }, ""]
    ]
  end

  def test_the_tui_answers_at7s_bounce_and_approval
    drive(AT7, stages) do |at, reached|
      assert_equal 9, reached.size
      owner = at.events.select { |e| e["author"] == "owner" }.map { |e| e["seq"] }
      assert_equal 2, owner.size
      assert_equal "done", at.normalized_projection["state"]
    end
  end

  AT8 = File.expand_path("../acceptance/008-dev-asks-the-owner", __dir__)

  # Cycle ask-the-owner 02: dev's question, replied to from the TUI.
  def test_the_tui_replies_to_at8s_question
    asked = [
      [->(f) { f.any? { |l| l.start_with?("> asked    r-0001  build  dev") && l.include?("Use tabs or spaces?") } }, "\r"],
      [->(f) { f.include?("reply  r-0001  build  dev") && f.none? { |l| l.start_with?("exit:") } }, "Spaces."],
      [->(f) { f.include?("Spaces._") }, "\x13"],
      [->(f) { f.include?("  nothing needs you") && f.last == "replied r-0001" }, ""]
    ]
    drive(AT8, asked) do |at, reached|
      assert_equal 4, reached.size
      assert_equal %w[question.answered], at.events.select { |e| e["author"] == "owner" }.map { |e| e["type"] }
    end
  end

  AT12 = File.expand_path("../acceptance/012-dev-offers-options", __dir__)

  # Cycle structured-questions 04: dev's question with options, picked from
  # the TUI through the real Actions::Reply (AT-12 and pick: are slice 02's).
  def test_the_tui_picks_an_option_for_at12s_question
    skip "AT-12 comes with structured-questions 02" unless Dir.exist?(AT12)

    picked = [
      [->(f) { f.any? { |l| l.start_with?("> asked    r-0001  build  dev") && l.include?("(2 options)") } }, "\r"],
      [->(f) { f.include?("pick:  [Spaces]  Tabs   other") && f.include?("note (optional)") }, "\t"],
      [->(f) { f.include?("pick:   Spaces  [Tabs]  other") }, "and fix .editorconfig"],
      [->(f) { f.include?("and fix .editorconfig_") }, "\x13"],
      [->(f) { f.include?("  nothing needs you") && f.last == "replied r-0001" }, ""]
    ]
    drive(AT12, picked) do |at, reached|
      assert_equal 5, reached.size
      answered = at.events.select { |e| e["author"] == "owner" }
      assert_equal %w[question.answered], answered.map { |e| e["type"] }
      assert_equal "Tabs", answered.first["payload"]["pick"]
    end
  end

  # Runs an AT with no scripted owner, answered from the TUI's real loop by
  # the stages' keys; its events must be exactly the AT's.
  def drive(dir, todo)
    Dir.mktmpdir("wf-e2e") do |tmp|
      r, w = IO.pipe
      out = StringIO.new
      screen = Screen.new(out)
      reached = []
      tui = nil
      at = AcceptanceRun.new(dir, File.realpath(tmp), scripted_owner: false).call do |run|
        key = run.owner_key
        tui = Fiber.new do
          Wf::Tui.run(store: run.store, owner_key_id: key.key_id, key: key, input: TickInput.new(Wf::Tui::Input.new(r)),
                      painter: screen, clock: run.clock, interval: 1)
        end
        run.clock.on_tick do
          tui.resume
          check, keys = todo.first
          if check&.call(screen.frame)
            reached << screen.frame
            w.write(keys)
            todo.shift
          end
        end
      end

      assert_empty todo, "stages left: #{todo.size}; last frame:\n#{screen.frame&.join("\n")}"
      header = "wf  owner #{at.owner_key.key_id}  #{at.store.root}  live 1" # the run, while it runs
      assert(reached.all? { |f| f.first == header && f.size == SIZE.first }, "every frame shows the owner's key")

      # The run is done and the TUI is back on the inbox; q ends it, which
      # restores the screen.
      w.write("q")
      tui.resume while tui.alive?
      assert out.string.start_with?(Wf::Tui::Painter::ALT_ON)
      assert out.string.end_with?(Wf::Tui::Painter::ALT_OFF)

      assert_equal 0, at.rc
      check_events(at, YAML.load_file(File.join(dir, "expected_events.yml")))
      owner = at.events.select { |e| e["author"] == "owner" }.map { |e| e["seq"] }
      assert_equal owner, owner & Wf::Signatures.verified(at.events).to_a, "the TUI's answers are signed"
      yield at, reached
    ensure
      r&.close
      w&.close
    end
  end
end
