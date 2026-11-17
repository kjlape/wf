# frozen_string_literal: true

require "test_helper"

# Owner events are signed with an ed25519 key bound to the run. Verification
# sits outside the fold: the projection takes the verified seqs as input.
class SignaturesTest < Minitest::Test
  include WfTestHelpers

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-sig"))
    @key = Wf::OwnerKey.init!(File.join(@tmp, "owner"))
    @other = Wf::OwnerKey.init!(File.join(@tmp, "other"))
    @store = Wf::Store.new(File.join(@tmp, ".wf"), clock: Wf::FakeClock.new)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def runner(type, payload) = @store.append("r-1", type: type, author: "runner", payload: payload)

  def owner_turn(key = @key)
    runner("workflow.bound", "workflow" => "fix", "digest" => "d")
    runner("run.started", "cause" => "start")
    runner("principal.bound", "role" => "owner", "key_id" => key.key_id, "public_key" => key.public_key)
    runner("step.entered", "from" => nil, "to" => "approve", "trigger" => "start", "turn" => 0,
                           "exits" => %w[approve changes blocked])
    runner("turn.started", "role" => "owner", "turn" => 1)
  end

  def answer(exit_name = "approve", signer: @key)
    @store.append("r-1", type: "step.reported", author: "owner",
                         payload: { "step" => "approve", "exit" => exit_name, "text_ref" => "abc" }, signer: signer)
  end

  def project = Wf::Signatures.project(@store.events("r-1"))

  def test_init_writes_a_private_key_readable_only_by_the_user
    path = File.join(@tmp, "owner", "key.pem")
    assert_equal 0o600, File.stat(path).mode & 0o777
    loaded = Wf::OwnerKey.load(File.join(@tmp, "owner"))
    assert_equal @key.key_id, loaded.key_id
    assert_nil Wf::OwnerKey.load(File.join(@tmp, "nobody"))
    assert_raises(Wf::OwnerKey::Error) { Wf::OwnerKey.init!(File.join(@tmp, "owner")) }
  end

  def test_a_signed_owner_report_is_accepted
    owner_turn
    e = answer
    assert_equal [@key.key_id, true], [e["key_id"], e["sig"].is_a?(String)]
    assert_equal Set[e["seq"]], Wf::Signatures.verified(@store.events("r-1"))
    s = project
    assert_equal "approve", s.report["exit"]
    assert_empty s.anomalies
  end

  def test_unsigned_badly_signed_or_foreign_key_reports_are_inert_anomalies
    owner_turn
    answer(signer: nil)
    answer(signer: @other)
    s = project
    assert_nil s.report
    assert_equal 2, s.anomalies.size
    assert(s.anomalies.all? { |a| a[:reason].include?("not signed by the run's owner key") })
  end

  def test_a_tampered_payload_fails
    owner_turn
    e = answer
    events = @store.events("r-1")
    tampered = events[0..-2] + [e.merge("payload" => e["payload"].merge("exit" => "changes"))]
    assert_empty Wf::Signatures.verified(tampered)
  end

  def test_the_signature_covers_seq_so_a_replayed_copy_fails
    owner_turn
    e = answer
    events = @store.events("r-1")
    copy = e.merge("seq" => e["seq"] + 1, "id" => "r-1:#{e["seq"] + 1}")
    assert_equal Set[e["seq"]], Wf::Signatures.verified(events + [copy])
  end

  def test_a_key_bound_by_anyone_but_the_runner_counts_for_nothing
    runner("workflow.bound", "workflow" => "fix", "digest" => "d")
    runner("run.started", "cause" => "start")
    @store.append("r-1", type: "principal.bound", author: "agent:r-1/dev",
                         payload: { "role" => "owner", "key_id" => @other.key_id, "public_key" => @other.public_key })
    answer(signer: @other)
    assert_empty Wf::Signatures.verified(@store.events("r-1"))
  end

  def test_the_fold_takes_the_verified_set_as_input
    owner_turn
    answer
    events = @store.events("r-1")
    assert_nil Wf::Projection.fold(events).report, "nothing is verified unless the caller says so"
    assert_equal "approve", Wf::Projection.fold(events, verified: Wf::Signatures.verified(events)).report["exit"]
  end

  # principal.bound is runner-authored and unsigned, so a direct append can
  # write a second one. Only the first per role binds a key.
  def test_a_later_principal_bound_does_not_replace_the_owner_key
    owner_turn
    runner("principal.bound", "role" => "owner", "key_id" => @other.key_id, "public_key" => @other.public_key)
    answer(signer: @other)
    assert_empty Wf::Signatures.verified(@store.events("r-1"))
    s = project
    assert_nil s.report
    assert_equal @key.key_id, s.principals["owner"]
  end

  def test_the_first_bound_key_still_verifies_after_a_later_principal_bound
    owner_turn
    runner("principal.bound", "role" => "owner", "key_id" => @other.key_id, "public_key" => @other.public_key)
    answer
    assert_equal "approve", project.report["exit"]
  end
end
