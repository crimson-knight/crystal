require "../../spec_helper"
require "../../../../src/crystal/vendor/beryl"

private alias Certificates = Crystal::Beryl::Certificates
private alias Verification = Certificates::ChainVerification

private def certificate_from_fixture(file : String) : Certificates::Certificate
  Certificates::Certificate.list_from_pem(File.read(datapath("beryl_client_certificates", file))).first
end

# Each search sees the start once, then the same elapsed time at every checkpoint.
private def bounded_verifier(store : Certificates::TrustStore, elapsed : Time::Span, signatures : UInt8 = 1_u8) : Verification
  start = Time::Instant.new(42_i64, 0)
  now = start
  clock = -> {
    reading = now
    now = start + elapsed
    reading
  }
  limits = Verification::Limits.new(largest_elapsed_time: 7_u8.milliseconds, largest_signature_check_count: signatures.to_i32)
  Verification.new(store, limits: limits, instant_source: clock)
end

describe Verification do
  describe "#verify" do
    leaf = certificate_from_fixture("server.pem")
    anchor = certificate_from_fixture("ca.pem")
    store = Certificates::TrustStore.new([anchor])

    it "returns the signed path from the leaf to the trusted anchor" do
      verifier = bounded_verifier(store, 2_u8.milliseconds)
      verifier.verify(leaf, time: leaf.not_before + 60_u8.seconds).should eq [leaf, anchor]
    end

    context "at the boundary of validity or work allowed" do
      it "accepts both endpoints of the leaf validity interval and the adjacent seconds inside" do
        [leaf.not_before, leaf.not_before + 1_u8.second, leaf.not_after - 1_u8.second, leaf.not_after].each do |time|
          bounded_verifier(store, 2_u8.milliseconds).verify(leaf, time: time).should eq [leaf, anchor]
        end
      end

      it "builds the signed path with one signature check exactly at the deadline" do
        verifier = bounded_verifier(store, 7_u8.milliseconds)
        verifier.verify(leaf, time: leaf.not_before).should eq [leaf, anchor]
      end
    end

    context "just past the boundary of validity or work allowed" do
      it "rejects the leaf one second outside either endpoint" do
        [leaf.not_before - 1_u8.second, leaf.not_after + 1_u8.second].each do |time|
          error = expect_raises(Certificates::VerificationFailed) do
            bounded_verifier(store, 2_u8.milliseconds).verify(leaf, time: time)
          end
          error.reason.should eq Certificates::FailureReason::LeafExpiredOrNotYetValid
          error.message.should eq "the leaf #{leaf.subject} is not valid at #{time} (#{leaf.not_before} to #{leaf.not_after})"
        end
      end

      it "stops one nanosecond over the deadline even though the diagnostic rounds to milliseconds" do
        verifier = bounded_verifier(store, 7_u8.milliseconds + 1_u8.nanosecond)
        error = expect_raises(Certificates::VerificationFailed) { verifier.verify(leaf, time: leaf.not_before) }
        error.reason.should eq Certificates::FailureReason::BudgetExceeded
        error.message.should eq "path building stopped at its budget: 7.0 ms elapsed"
      end

      it "refuses the first signature check when the work budget is zero" do
        verifier = bounded_verifier(store, 2_u8.milliseconds, signatures: 0_u8)
        error = expect_raises(Certificates::VerificationFailed) { verifier.verify(leaf, time: leaf.not_before) }
        error.reason.should eq Certificates::FailureReason::BudgetExceeded
        error.message.should eq "path building stopped at its budget: 0 signatures checked"
      end
    end

    it "refuses a valid leaf when the anchor is missing" do
      empty_store = Certificates::TrustStore.new([] of Certificates::Certificate)
      verifier = bounded_verifier(empty_store, 2_u8.milliseconds)
      error = expect_raises(Certificates::VerificationFailed) { verifier.verify(leaf, time: leaf.not_before) }
      error.reason.should eq Certificates::FailureReason::NoTrustedPath
      error.message.should eq "no path from #{leaf.subject} to a trust anchor passed every check"
    end
  end
end
