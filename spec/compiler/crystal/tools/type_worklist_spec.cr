require "../../../spec_helper"

describe Crystal::Program do
  describe "#record_worklist" do
    it "limits both recorders to the selected program across two ordinary analyses" do
      source = "def identity(value)\n value\nend\nidentity(1)\nidentity(2_i64)\nidentity(3)"
      before = semantic(source).program
      before.strict_tool_recorder.should be_nil
      before.instantiation_records.should be_nil

      program = Crystal::Program.new
      recorder = Crystal::TypeWorklist::Recorder.new
      program.record_worklist(recorder)
      recorder.list_of_targets.should be_empty
      program.semantic(program.normalize(parse(source, filename: "identity.cr")))
      recorder.list_of_targets.size.should eq(2)
      program.instantiation_records.try(&.size).should eq(2)
      worklist = Crystal::TypeWorklist.new(program, recorder, "app")
      worklist.rank(0_u32).should be_empty
      worklist.rank(1_u32).first.copies_avoided.should eq(1)
      worklist.rank(UInt32::MAX).size.should eq(1)
      worklist.rank(0_u32).should be_empty

      after = semantic(source).program
      after.strict_tool_recorder.should be_nil
      after.instantiation_records.should be_nil
      recorder.list_of_targets.size.should eq(2)
    end
  end
end
