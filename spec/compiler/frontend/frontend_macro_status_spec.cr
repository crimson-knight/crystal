require "../spec_helper"

describe Crystal::Program::InProcessMacroStatus do
  describe ".new" do
    it "encodes helper success in one byte" do
      ok = Crystal::Program::InProcessMacroStatus.new(0_u8)
      ok.exit_code.should be_a(UInt8)
      ok.success?.should be_true
      ok.to_s.should eq("0")
    end

    context "at the boundary of the two helper outcomes" do
      it "reports code one as failure" do
        failure = Crystal::Program::InProcessMacroStatus.new(1_u8)
        failure.exit_code.should eq(1_u8)
        failure.success?.should be_false
        failure.to_s.should eq("1")
      end
    end

    context "just past the boundary of the two helper outcomes" do
      it "rejects a reactor refusal as a helper status" do
        expect_raises(ArgumentError, "invalid helper exit code 2") do
          Crystal::Program::InProcessMacroStatus.new(2_u8)
        end
        expect_raises(ArgumentError, "invalid helper exit code 255") do
          Crystal::Program::InProcessMacroStatus.new(255_u8)
        end
      end
    end
  end
end
