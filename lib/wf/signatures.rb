# frozen_string_literal: true

require "json"
require "set"
require_relative "owner_key"
require_relative "projection"

module Wf
  # Signature checks for owner-authored events, kept outside the fold: the
  # projection stays plain Ruby, and takes the verified seqs as input.
  #
  # The signed bytes are the canonical JSON (keys sorted, at every depth) of
  # the envelope as stored, with seq and ts assigned and without sig. So a
  # copy of a signed event at another seq, or in another run, fails.
  module Signatures
    OWNER = "owner"

    module_function

    def canonical(event) = JSON.generate(sorted(event.except("sig")))

    # The seqs of owner events signed by the key a runner-authored
    # principal.bound bound for the owner earlier in the same log. Only the
    # first binding counts, as in the projection: runner events are unsigned.
    def verified(events)
      bound = nil
      events.each_with_object(Set.new) do |e, ok|
        if e["author"] == Projection::RUNNER && e["type"] == "principal.bound" && e.dig("payload", "role") == OWNER
          bound ||= e
        elsif e["author"] == OWNER && bound && signed_by?(e, bound)
          ok << e["seq"]
        end
      end
    end

    # The projection over a log, with its owner signatures checked.
    def project(events) = Projection.fold(events, verified: verified(events))

    def signed_by?(event, bound)
      p = bound["payload"]
      event["run"] == bound["run"] && event["key_id"] == p["key_id"] && event["sig"].is_a?(String) &&
        OwnerKey.key_id_for(p["public_key"].to_s) == p["key_id"] &&
        OwnerKey.verify(p["public_key"], event["sig"], canonical(event))
    rescue ArgumentError
      false
    end

    def sorted(v)
      case v
      when Hash then v.keys.sort.to_h { |k| [k, sorted(v[k])] }
      when Array then v.map { |x| sorted(x) }
      else v
      end
    end
  end
end
