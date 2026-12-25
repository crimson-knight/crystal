require "../../../spec_helper"

describe Crystal::Program do
  describe "#record_worklist" do
    it "limits both recorders to the selected program across two ordinary analyses" do
      source = "def identity(value)\n value\nend\ndef other(value)\n value\nend\nidentity(1)\nidentity(2_i64)\nidentity(3)\nother(true)"
      before = semantic(source).program
      before.strict_tool_recorder.should be_nil
      before.instantiation_records.should be_nil

      program = Crystal::Program.new
      recorder = Crystal::TypeWorklist::Recorder.new
      program.record_worklist(recorder)
      recorder.list_of_targets.should be_empty
      program.semantic(program.normalize(parse(source, filename: "identity.cr")))
      recorder.list_of_targets.size.should eq(3)
      program.instantiation_records.try(&.size).should eq(3)
      worklist = Crystal::TypeWorklist.new(program, recorder, "app")
      worklist.rank(0_u32).should be_empty
      first = worklist.rank(1_u32)
      first.size.should eq(1)
      first.first.copies_avoided.should eq(1)
      worklist.rank(UInt32::MAX).map(&.subject).should eq(["::identity", "::other"])
      first.size.should eq(1)
      worklist.rank(0_u32).should be_empty

      after = semantic(source).program
      after.strict_tool_recorder.should be_nil
      after.instantiation_records.should be_nil
      recorder.list_of_targets.size.should eq(3)
    end

    context "at the boundary before the first call" do
      it "enables two empty recorders" do
        program = Crystal::Program.new
        recorder = Crystal::TypeWorklist::Recorder.new
        program.record_worklist(recorder)
        program.strict_tool_recorder.should be(recorder)
        program.instantiation_records.try(&.size).should eq(0)
      end
    end

    context "just past the boundary of the selected program" do
      it "leaves a second program without a recorder" do
        Crystal::Program.new.record_worklist(Crystal::TypeWorklist::Recorder.new)
        Crystal::Program.new.strict_tool_recorder.should be_nil
      end
    end
  end
end

private def record_copies(calls : String) : Crystal::TypeWorklist::Recorder
  program = Crystal::Program.new
  recorder = Crystal::TypeWorklist::Recorder.new
  program.record_worklist(recorder)
  program.semantic(program.normalize(parse("def item(value)\n value\nend\n#{calls}")))
  recorder
end

describe Crystal::TypeWorklist::Recorder do
  describe "#record_declaration" do
    it "records the call targets without building the strict conversion index" do
      recorder = record_copies("item(1)")
      recorder.list_of_targets.size.should eq(1)
      recorder.declared_def_ids.should be_empty
    end

    context "at the boundary of zero calls" do
      it "does not retain the declaration" do
        record_copies("").declared_def_ids.should be_empty
      end
    end

    context "just past the boundary of a single variant" do
      it "keeps both targets and leaves the declaration index empty" do
        recorder = record_copies("item(1)\nitem(true)")
        recorder.list_of_targets.size.should eq(2)
        recorder.declared_def_ids.should be_empty
      end
    end
  end

  describe "#record_instance" do
    it "keeps the typed result for each argument variant" do
      recorder = record_copies("item(1)\nitem(true)")
      recorder.list_of_targets.values.map(&.type.to_s).sort!.should eq(["Bool", "Int32"])
    end

    context "at the boundary of one distinct signature" do
      it "retains the original target on a cache hit" do
        record_copies("item(1)\nitem(2)").list_of_targets.size.should eq(1)
      end
    end

    context "just past the boundary of reachable calls" do
      it "excludes uncalled declarations" do
        record_copies("").list_of_targets.should be_empty
      end
    end
  end
end

private def specialization_worklist(source : String, scope : String = "app", filename : String = "test.cr") : Crystal::TypeWorklist
  program = Crystal::Program.new
  recorder = Crystal::TypeWorklist::Recorder.new
  program.record_worklist(recorder)
  program.semantic(program.normalize(parse(source, filename: filename)))
  Crystal::TypeWorklist.new(program, recorder, scope)
end

private def worklist_entry : Crystal::TypeWorklist::Entry
  site = Crystal::TypeWorklist::Site.new("app", "counter.cr", 1_u32, 1_u32, 1_u32)
  Crystal::TypeWorklist::Entry.new("ivar", "Counter#@count", site)
end

describe Crystal::TypeWorklist do
  describe ".new" do
    it "recognizes application source under a directory containing lib in its name" do
      source = "def keep(value)\n value\nend\nkeep(1)"
      specialization_worklist(source, "app", "/example/library/test.cr").rank(1_u32).first.scope.should eq("app")
    end

    context "at the boundary of a lib path component" do
      it "includes the first component of an already relative filename" do
        source = "def keep(value)\n value\nend\nkeep(1)"
        specialization_worklist(source, "shards", "lib/pkg/test.cr").rank(1_u32).first.scope.should eq("shards")
      end

      it "selects the dependency" do
        source = "def keep(value)\n value\nend\nkeep(1)"
        specialization_worklist(source, "shards", "/example/lib/pkg/test.cr").rank(1_u32).first.scope.should eq("shards")
      end
    end

    context "just past the boundary of a lib path component" do
      it "rejects a missing or unrelated recorder before collecting entries" do
        program = Crystal::Program.new
        other = Crystal::TypeWorklist::Recorder.new
        expect_raises(ArgumentError, "Expected the recorder installed on this program") do
          Crystal::TypeWorklist.new(program, other, "all")
        end
        program.record_worklist(Crystal::TypeWorklist::Recorder.new)
        expect_raises(ArgumentError, "Expected the recorder installed on this program") do
          Crystal::TypeWorklist.new(program, other, "all")
        end
      end

      it "rejects unknown scopes before ranking" do
        expect_raises(ArgumentError, "Unknown worklist scope: libs") { specialization_worklist("1", "libs") }
      end

      it "excludes sibling directories from shards" do
        source = "def keep(value)\n value\nend\nkeep(1)"
        specialization_worklist(source, "shards", "/example/libs/test.cr").rank(1_u32).should be_empty
      end
    end
  end

  describe "#rank" do
    it "retains distinct overloads at their own locations" do
      rows = specialization_worklist("def pick(value : Int32)\n value\nend\ndef pick(value : Int64)\n value\nend\npick(1)\npick(2_i64)").rank(2_u32)
      rows.map(&.line).should eq([1, 4])
      rows.map(&.copies_avoided).should eq([0, 0])
    end

    context "at the boundary of the last signed integer width" do
      it "represents every UInt64 and Int128 as Int128" do
        rows = specialization_worklist("def pick(value)\n value\nend\npick(1_u64)\npick(-1_i128)").rank(1_u32)
        rows.first.list_of_suggestions.should eq(["(Int128)"])
        rows.first.copies_avoided.should eq(1)
      end
    end

    context "just past the boundary of the last signed integer width" do
      it "credits no savings for UInt128 with a negative integer" do
        rows = specialization_worklist("def pick(value)\n value\nend\npick(1_u128)\npick(-1_i128)").rank(1_u32)
        rows.first.list_of_suggestions.should_not contain("(Int128)")
        rows.first.copies_avoided.should eq(0)
      end
    end
  end
end

describe Crystal::TypeWorklist::Entry do
  describe "#estimated_bytes_saved" do
    it "uses per-instance bytes until a population is known" do
      entry = worklist_entry
      entry.bytes_saved = 16_u64
      entry.estimated_bytes_saved.should eq(16)
      entry.instance_count = 3_u64
      entry.estimated_bytes_saved.should eq(48)
      entry.instance_count = 0_u64
      entry.estimated_bytes_saved.should eq(0)
    end

    context "at the boundary of representable savings" do
      it "retains the maximum UInt64" do
        entry = worklist_entry
        entry.bytes_saved = 1_u64
        entry.instance_count = UInt64::MAX
        entry.estimated_bytes_saved.should eq(UInt64::MAX)
      end
    end

    context "just past the boundary of representable savings" do
      it "refuses to wrap the product" do
        entry = worklist_entry
        entry.bytes_saved = 16_u64
        entry.instance_count = 1_u64 << 60
        expect_raises(OverflowError, "Arithmetic overflow") { entry.estimated_bytes_saved }
      end
    end
  end

  describe "#print_to" do
    it "shows the observed return value and argument in text" do
      entry = specialization_worklist("def keep(value)\n value\nend\nkeep(1)").rank(1_u32).first
      output = IO::Memory.new
      entry.print_to(output)
      output.to_s.should contain("(Int32) -> Int32")
    end

    context "at the boundary of an empty list of signatures" do
      it "renders a field without extra signature lines" do
        output = IO::Memory.new
        entry = worklist_entry
        entry.list_of_suggestions << "UInt8"
        entry.print_to(output)
        output.to_s.should end_with("suggested UInt8\n")
      end
    end

    context "just past the boundary of writable output" do
      it "propagates a closed stream" do
        output = IO::Memory.new
        output.close
        expect_raises(IO::Error, "Closed stream") { worklist_entry.print_to(output) }
      end
    end
  end
end
