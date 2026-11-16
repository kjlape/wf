# frozen_string_literal: true

require "test_helper"

class TrustTest < Minitest::Test
  include WfTestHelpers

  def test_untrusted_digest_is_refused_before_evaluation
    with_tmp do |dir|
      marker = File.join(dir, "evaluated")
      path = File.join(dir, "workflow.rb")
      File.write(path, %(File.write(#{marker.inspect}, "yes")\n#{HELLO}))
      trust = Wf::Trust.new(File.join(dir, "trust"))
      err = assert_raises(Wf::Loader::Untrusted) { Wf::Loader.load_file(path, trust: trust) }
      digest = Digest::SHA256.file(path).hexdigest
      assert_equal "wf: workflow.rb is not trusted (sha256 #{digest}). Review it, then run: wf trust #{digest}", err.message
      refute File.exist?(marker), "workflow.rb was evaluated before the trust check"

      trust.trust!(digest)
      Wf::Loader.load_file(path, trust: trust)
      assert File.exist?(marker)
    end
  end

  def test_trust_dir_is_user_level
    assert_equal "/x/state/wf/trust", Wf::Trust.from_env("XDG_STATE_HOME" => "/x/state").dir
    assert_equal File.join(Dir.home, ".local/state/wf/trust"), Wf::Trust.from_env({}).dir
  end

  def test_trust_rejects_non_digests
    with_tmp { |dir| assert_raises(ArgumentError) { Wf::Trust.new(dir).trust!("../../etc") } }
  end
end
