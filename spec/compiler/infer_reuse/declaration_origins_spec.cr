# crystal: strict
require "../../spec_helper"

private def origin_program(source : String) : {Crystal::Program, Crystal::InferReuse::SourceRecord}
  program = Crystal::Program.new
  record = Crystal::InferReuse::SourceRecord.new
  program.infer_reuse_record = record
  parser = program.new_parser(source)
  parser.filename = "origin.cr"
  program.semantic(program.normalize(parser.parse))
  {program, record}
end

private def origin_replay(name : String, body : String, invocation : String) : {Crystal::InferReuse::MethodListReplay, Crystal::InferReuse::FileEdit, Crystal::Type}
  file = "#{name}.cr"
  original = "class Owner\n#{body}#{invocation}end\n"
  changed = original.sub(invocation + "end\n", "  def earlier; end\n" + invocation + "end\n")
  program = semantic(original, filename: file).program
  owner = program.types["Owner"]
  retained = owner.lookup_defs_without_parents("kept").first
  edit = Crystal::InferReuse::FileEdit.compare(program, file, original, changed)
  edit.shift_program_lines
  added = edit.list_of_added_defs.first.new_def
  added.owner = owner
  read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [retained], nil, false)
  replay = Crystal::InferReuse::MethodListReplay.new([read], [added], [] of Crystal::Def)
  {replay, edit, owner}
end

describe Crystal::InferReuse::MethodListReplay do
  describe "#check_origins" do
    it "matches a direct declaration with its own opening after the insertion" do
      replay, edit, owner = origin_replay("direct", "", "  def kept; end\n")
      replay.complete?.should be_false
      replay.check_origins([edit])
      replay.complete?.should be_false
      replay.methods(owner, "methods").map(&.name).should eq(["earlier", "kept"])
      replay.complete?.should be_true
    end

    context "at the boundary of a known lexical owner" do
      it "retains the last direct declaration when the owner also has a nested type" do
        replay, edit, owner = origin_replay("nested", "  class Source\n    def kept; end\n  end\n", "  def kept; end\n")
        replay.check_origins([edit])
        replay.methods(owner, "methods").last.owner.same?(owner).should be_true
      end
    end

    context "just past the boundary of a direct declaration" do
      it "refuses a physical site copied from a nested owner before consuming the read" do
        replay, edit, owner = origin_replay("copied", "  class Source\n    def kept; end\n  end\n", "  {{ Source.methods.first }}\n")
        copied = owner.lookup_defs_without_parents("kept").first
        copied.location.try(&.line_number).should eq(3_u8)
        copied.owner.same?(owner).should be_true
        expect_raises(Crystal::InferReuse::Refusal, "cannot prove the declaration order of methods for Owner") do
          replay.check_origins([edit])
        end
        replay.complete?.should be_false
      end

      it "refuses missing source evidence" do
        replay, _, _ = origin_replay("absent", "", "  def kept; end\n")
        expect_raises(Crystal::InferReuse::Refusal, "cannot prove the declaration order of methods for Owner") do
          replay.check_origins([] of Crystal::InferReuse::FileEdit)
        end
        replay.complete?.should be_false
      end
    end
  end

  describe ".lists?" do
    it "includes the ancestor's generic table for a name query" do
      program = semantic("class Parent(T)\n  def spot; end\nend\nclass Child < Parent(UInt8)\nend").program
      parent = program.types["Parent"]
      child = program.types["Child"]
      Crystal::InferReuse::MethodListReplay.lists?(child, "all_methods", parent).should be_true
      Crystal::InferReuse::MethodListReplay.lists?(child, "methods", parent).should be_false
      query = Crystal::InferReuse::MethodListRead.new(child, "has_method?", [] of Crystal::Def, "spot", true)
      replay = Crystal::InferReuse::MethodListReplay.new([query], [] of Crystal::Def, parent.lookup_defs_without_parents("spot"))
      expect_raises(Crystal::InferReuse::Refusal, "a macro asked Child.has_method?(spot) of a removed method") do
        replay.has_method?(child, "spot")
      end
      replay.complete?.should be_true
    end

    context "at the boundary of the final member" do
      it "keeps the backing table's identity after the last removal" do
        program = semantic("class Parent(T)\n  def spot; end\nend\nclass Child < Parent(UInt8)\nend").program
        parent, child = program.types["Parent"], program.types["Child"]
        child.has_def?("spot").should be_true
        parent.defs.try &.clear
        child.has_def?("spot").should be_false
        Crystal::InferReuse::MethodListReplay.lists?(child, "all_methods", parent).should be_true
      end
    end

    context "just past the boundary of a shared table" do
      it "distinguishes unrelated owners whose tables are both absent" do
        program = semantic("module Left\nend\nmodule Right\nend").program
        left, right = program.types["Left"], program.types["Right"]
        left.defs.should be_nil
        right.defs.should be_nil
        Crystal::InferReuse::MethodListReplay.lists?(left, "all_methods", right).should be_false
      end
    end
  end
end

private def source_of_method : String
  "class Base\n  def kept : UInt8\n    1_u8\n  end\nend\n"
end

describe Crystal::InferReuse::SourceRecord do
  describe "#note_body_read" do
    it "records a physical body only once" do
      program, record = origin_program(source_of_method)
      declaration = program.types["Base"].lookup_defs("kept").first
      record.note_body_read(declaration, "emit", nil)
      record.note_body_read(declaration, "body", nil)
      record.list_of_def_body_reads.should eq([Crystal::InferReuse::SourceRecord::DefBodyRead.new("origin.cr", "kept", 2_u8.to_i32, 4_u8.to_i32)])
    end

    context "at the boundary of a complete span" do
      it "records a single line" do
        program, record = origin_program("class Leaf\n  def only; end\nend")
        record.note_body_read(program.types["Leaf"].lookup_defs("only").first, "emit", nil)
        read = record.list_of_def_body_reads.first
        read.last_line.should eq(read.first_line)
        record.blocked_reason.should be_nil
      end
    end

    context "just past the boundary of a complete span" do
      it "blocks a missing end instead of trusting an empty dependency" do
        program, record = origin_program(source_of_method)
        declaration = program.types["Base"].lookup_defs("kept").first
        declaration.end_location = nil
        record.note_body_read(declaration, "emit", nil)
        record.blocked_reason.try(&.includes?("has no source lines")).should be_true
        record.list_of_def_body_reads.empty?.should be_true
        record.blocked_reason.nil?.should be_false
      end
    end
  end

  describe "#note_generated_method" do
    it "retains the generated owner across later reads" do
      program, record = origin_program("class Owner\nend\n{{ Owner.methods.size }}")
      owner = program.types["Owner"].as?(Crystal::ModuleType) || fail "missing owner"
      record.check_generated_methods
      record.note_generated_method(owner)
      record.note_generated_method(owner)
      expect_raises(Crystal::InferReuse::Refusal, "a macro read methods of Owner generated during type inference") do
        record.check_generated_methods
      end
    end

    context "at the boundary of a different receiver" do
      it "keeps a direct child listing when the parent acquires a definition" do
        program, record = origin_program("class Owner\nend\nclass Child < Owner\nend\n{{ Child.methods.size }}")
        owner = program.types["Owner"].as?(Crystal::ModuleType) || fail "missing owner"
        record.note_generated_method(owner)
        record.check_generated_methods
        record.list_of_method_list_expansions.size.should eq(1_u8)
      end
    end

    context "just past the boundary of a direct receiver" do
      it "checks an inherited read too" do
        program, record = origin_program("class Owner\nend\nclass Child < Owner\nend\n{{ Child.all_methods.size }}")
        owner = program.types["Owner"].as?(Crystal::ModuleType) || fail "missing owner"
        record.note_generated_method(owner)
        expect_raises(Crystal::InferReuse::Refusal, "a macro read methods of Child generated during type inference") do
          record.check_generated_methods
        end
      end
    end
  end

  describe "#check_generated_methods" do
    it "accepts a stable recorded question" do
      _, record = origin_program("class Owner\nend\n{{ Owner.has_method?(\"ghost\") }}")
      record.check_generated_methods
      record.list_of_method_list_expansions.first.list_of_reads.first.answer.should be_false
    end

    context "at the boundary of a generated definition without observations" do
      it "leaves unrelated calls eligible" do
        program, record = origin_program("class Owner\nend")
        owner = program.types["Owner"].as?(Crystal::ModuleType) || fail "missing owner"
        record.note_generated_method(owner)
        record.check_generated_methods
        record.blocked_reason.should be_nil
      end
    end

    context "just past the boundary of a stable method set" do
      it "refuses a dependent name query regardless of when the read was added" do
        program, record = origin_program("class Owner\nend")
        owner = program.types["Owner"].as?(Crystal::ModuleType) || fail "missing owner"
        record.note_generated_method(owner)
        record.check_generated_methods
        program.expand_macro(parse(%({{ Owner.has_method?("ghost") }})), program, nil, nil)
        expect_raises(Crystal::InferReuse::Refusal, "a macro read methods of Owner generated during type inference") do
          record.check_generated_methods
        end
      end
    end
  end
end

describe Crystal::MacroInterpreter do
  describe "#visit" do
    it "records the interpolated body even without a call to body" do
      program, record = origin_program(source_of_method + "class Copy\n  {{ Base.methods.first }}\nend")
      program.types["Copy"].lookup_defs_without_parents("kept").size.should eq(1_u8)
      record.list_of_def_body_reads.map(&.name).should eq(["kept"])
    end

    context "at the boundary of the last emitted declaration" do
      it "tracks only the selected method" do
        _, record = origin_program(source_of_method + "class Copy\n  {{ Base.methods.last }}\nend")
        record.list_of_def_body_reads.size.should eq(1_u8)
      end
    end

    context "just past the boundary of an emitted declaration" do
      it "keeps a method name independent of the body" do
        _, record = origin_program(source_of_method + "{{ Base.methods.first.name.stringify }}")
        record.list_of_def_body_reads.should be_empty
        record.blocked_reason.should be_nil
      end
    end
  end
end

describe Crystal::Def do
  describe "#interpret" do
    it "records explicit inspection of a declaration" do
      _, record = origin_program(source_of_method + "{{ Base.methods.first.body }}")
      record.list_of_def_body_reads.map(&.name).should eq(["kept"])
    end

    context "at the boundary of a stringified body" do
      it "retains its source coordinates" do
        _, record = origin_program(source_of_method + "{{ Base.methods.first.stringify }}")
        record.list_of_def_body_reads.first.last_line.should eq(4_u8)
      end
    end

    context "just past the boundary of a body dependency" do
      it "allows a pure argument query" do
        _, record = origin_program(source_of_method + "{{ Base.methods.first.args.size }}")
        record.list_of_def_body_reads.should be_empty
        record.blocked_reason.should be_nil
      end
    end
  end
end

private def missing_source(call : String) : String
  "class Box\n  macro method_missing(call)\n    1_u8\n  end\n  def go; #{call}; end\nend\nbox = Box.new\nbox.go\n"
end

describe Crystal::Type do
  describe "#define_method_from_method_missing" do
    it "adds the synthesized method before the next observation" do
      program, record = origin_program(missing_source("ghost"))
      program.types["Box"].has_def?("ghost").should be_true
      record.check_generated_methods
    end

    context "at the boundary of an unchanged receiver" do
      it "permits reading a different table" do
        program, record = origin_program(missing_source("ghost") + "class Peer\nend\n{{ Peer.methods.size }}")
        record.check_generated_methods
        program.types["Peer"].has_def?("ghost").should be_false
      end
    end

    context "just past the boundary of a stable owner" do
      it "rejects observations of the generated method" do
        _, record = origin_program(missing_source("ghost") + "{{ Box.methods.size }}")
        expect_raises(Crystal::InferReuse::Refusal, "a macro read methods of Box generated during type inference") do
          record.check_generated_methods
        end
      end
    end
  end
end

private def polymorphic_call(body : String, observation : String) : String
  <<-CRYSTAL
    class Ancestor
      def chosen : String
        #{body}
      end
    end
    class Descendant < Ancestor
    end
    def choose
      true
    end
    target = choose ? Ancestor.new : Descendant.new
    target.chosen
    #{observation}
    CRYSTAL
end

describe Crystal::VirtualTypeLookup do
  describe "#lookup_matches" do
    it "installs the delayed specialization in the subtype table" do
      program, record = origin_program(polymorphic_call("{{ @type.name.stringify }}", ""))
      program.types["Descendant"].lookup_defs_without_parents("chosen").size.should eq(1_u8)
      record.check_generated_methods
    end

    context "at the boundary of inherited lookup" do
      it "leaves a regular inherited method on its original owner" do
        program, record = origin_program(polymorphic_call(%("ordinary"), "{{ Descendant.methods.size }}"))
        program.types["Descendant"].lookup_defs_without_parents("chosen").should be_empty
        record.check_generated_methods
      end
    end

    context "just past the boundary of ordinary inheritance" do
      it "refuses a listing affected by the delayed copy" do
        _, record = origin_program(polymorphic_call("{{ @type.name.stringify }}", "{{ Descendant.methods.size }}"))
        expect_raises(Crystal::InferReuse::Refusal, "a macro read methods of Descendant generated during type inference") do
          record.check_generated_methods
        end
      end
    end
  end
end
