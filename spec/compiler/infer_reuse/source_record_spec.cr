# crystal: strict
require "../../spec_helper"

private def listening_for_methods(program : Crystal::Program) : Crystal::InferReuse::SourceRecord
  record = Crystal::InferReuse::SourceRecord.new
  rerun = Crystal::InferReuse::MacroRerun.new(program, nil, nil, Crystal::Nop.new, program, nil, nil, nil)
  record.method_list_frames.push(nil, false, rerun)
  record
end

describe Crystal::InferReuse::SourceRecord do
  describe "#note_changed_method_order" do
    it "records the first observation but refuses a new listing of the edited class" do
      program = top_level_semantic("class Foo\nend").program
      owner = program.types["Foo"]
      read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [] of Crystal::Def, nil, false)
      record = listening_for_methods(program)
      record.add_method_list_read(read)
      expansion = record.list_of_method_list_expansions.first
      expansion.list_of_reads.should eq([read])
      record.note_changed_method_order(owner)
      expect_raises(Crystal::InferReuse::Refusal, "a new macro read the methods of Foo after its method table changed") do
        record.add_method_list_read(read)
      end
      expansion.list_of_reads.should eq([read])
    end

    context "at the boundary of a repeated change" do
      it "leaves a different owner's first observation available" do
        program = top_level_semantic("class Foo\nend\nclass Peer\nend").program
        record = listening_for_methods(program)
        2_u8.times { record.note_changed_method_order(program.types["Foo"]) }
        read = Crystal::InferReuse::MethodListRead.new(program.types["Peer"], "methods", [] of Crystal::Def, nil, false)
        record.add_method_list_read(read)
        record.list_of_method_list_expansions.first.list_of_reads.should eq([read])
      end
    end

    context "just past the boundary of the first owner" do
      it "refuses a new listing for each owner after a second owner changes" do
        program = top_level_semantic("class Foo\nend\nclass Peer\nend").program
        record = listening_for_methods(program)
        owners = {program.types["Foo"], program.types["Peer"]}
        owners.each { |owner| record.note_changed_method_order(owner) }
        owners.each do |owner|
          read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [] of Crystal::Def, nil, false)
          expect_raises(Crystal::InferReuse::Refusal, "a new macro read the methods of #{owner} after its method table changed") do
            record.add_method_list_read(read)
          end
        end
        record.list_of_method_list_expansions.should be_empty
      end
    end
  end

  describe "#add_method_list_read" do
    it "retains a listing of an unrelated class" do
      program = top_level_semantic("class Foo\nend\nclass Other\nend").program
      record = listening_for_methods(program)
      record.note_changed_method_order(program.types["Foo"])
      other = Crystal::InferReuse::MethodListRead.new(program.types["Other"], "methods", [] of Crystal::Def, nil, false)
      record.add_method_list_read(other)
      record.list_of_method_list_expansions.first.list_of_reads.should eq([other])
    end

    context "at the boundary of a changed owner's method list" do
      it "allows a name test and a direct listing on a child" do
        program = top_level_semantic("class Parent\nend\nclass Child < Parent\nend").program
        record = listening_for_methods(program)
        parent = program.types["Parent"]
        record.note_changed_method_order(parent)
        question = Crystal::InferReuse::MethodListRead.new(parent, "has_method?", [] of Crystal::Def, "spare", true)
        direct = Crystal::InferReuse::MethodListRead.new(program.types["Child"], "methods", [] of Crystal::Def, nil, false)
        record.add_method_list_read(question)
        record.add_method_list_read(direct)
        record.list_of_method_list_expansions.first.list_of_reads.should eq([question, direct])
      end
    end

    context "just past the boundary of a changed owner's method list" do
      it "refuses a new listing that includes the altered parent" do
        program = top_level_semantic("class Parent\nend\nclass Child < Parent\nend").program
        record = listening_for_methods(program)
        record.note_changed_method_order(program.types["Parent"])
        inherited = Crystal::InferReuse::MethodListRead.new(program.types["Child"], "all_methods", [] of Crystal::Def, nil, false)
        expect_raises(Crystal::InferReuse::Refusal, "a new macro read the methods of Child after its method table changed") do
          record.add_method_list_read(inherited)
        end
        record.list_of_method_list_expansions.should be_empty
      end
    end
  end
end
