# crystal: strict
require "../../spec_helper"

private def macro_lookup_program : Crystal::Program
  semantic(<<-CRYSTAL).program
    class Parent
    end
    class Child < Parent
    end
    class Other
    end
    CRYSTAL
end

describe Crystal::InferReuse::SourceRecord do
  describe "#add_macro_lookup" do
    it "retains two independent callers of the same macro" do
      program = macro_lookup_program
      record = Crystal::InferReuse::SourceRecord.new
      child = program.types["Child"]
      other = program.types["Other"]
      record.add_macro_lookup(Crystal::Call.new(nil, "take"), child)
      record.add_macro_lookup(Crystal::Call.new(nil, "take"), other)
      record.may_shadow_macro?("take", child.metaclass).should be_true
      record.may_shadow_macro?("take", other.metaclass).should be_true
    end

    context "at the boundary of an implicit call" do
      it "retains the original receiver when a later call has a with scope" do
        program = macro_lookup_program
        child = program.types["Child"]
        other = program.types["Other"]
        record = Crystal::InferReuse::SourceRecord.new
        call = Crystal::Call.new(nil, "take")
        call.scope = child
        record.may_shadow_macro?("take", child).should be_false

        record.add_macro_lookup(call, nil)
        record.may_shadow_macro?("take", child).should be_true
        record.may_shadow_macro?("take", other).should be_false

        call.with_scope = other
        record.add_macro_lookup(call, nil)
        record.may_shadow_macro?("take", other).should be_true
        record.may_shadow_macro?("take", child).should be_true
      end
    end

    context "just past the boundary with an explicit receiver" do
      it "records the receiver's metaclass even when the call has no implicit scope" do
        program = macro_lookup_program
        child = program.types["Child"]
        record = Crystal::InferReuse::SourceRecord.new
        record.add_macro_lookup(Crystal::Call.new(nil, "take"), child)
        record.may_shadow_macro?("take", child.metaclass).should be_true
        record.may_shadow_macro?("take", child).should be_false
      end
    end
  end

  describe "#may_shadow_macro?" do
    it "checks a method in a module included by the caller" do
      program = semantic("module Helpers\nend\nclass Caller\n  include Helpers\nend").program
      record = Crystal::InferReuse::SourceRecord.new
      call = Crystal::Call.new(nil, "take")
      call.scope = program.types["Caller"]
      record.add_macro_lookup(call, nil)
      record.may_shadow_macro?("take", program.types["Helpers"]).should be_true
    end

    context "at the boundary of an inherited lookup" do
      it "checks the parent on the same side of the type" do
        program = macro_lookup_program
        child = program.types["Child"]
        parent = program.types["Parent"]
        record = Crystal::InferReuse::SourceRecord.new
        call = Crystal::Call.new(nil, "take")
        call.scope = child
        record.add_macro_lookup(call, nil)
        record.may_shadow_macro?("take", parent).should be_true
        record.may_shadow_macro?("take", parent.metaclass).should be_false
        record.add_macro_lookup(call, child)
        record.may_shadow_macro?("take", parent.metaclass).should be_true
      end
    end

    context "just past the boundary with an unrelated type or missing name" do
      it "leaves other methods alone" do
        program = macro_lookup_program
        child = program.types["Child"]
        record = Crystal::InferReuse::SourceRecord.new
        record.add_macro_lookup(Crystal::Call.new(nil, "take"), child)
        record.may_shadow_macro?("take", program.types["Other"].metaclass).should be_false
        record.may_shadow_macro?("another", child.metaclass).should be_false
      end
    end
  end
end

private def with_macro_record(source : String) : {Crystal::Program, Crystal::InferReuse::SourceRecord}
  program = Crystal::Program.new
  record = Crystal::InferReuse::SourceRecord.new
  program.infer_reuse_record = record
  program.define_crystal_constants
  program.semantic(program.normalize(program.new_parser(source).parse))
  {program, record}
end

describe Crystal::SemanticVisitor do
  describe "#expand_macro" do
    it "records the implicit receiver of an expansion in a typed method" do
      program, record = with_macro_record(<<-CRYSTAL)
        macro take(x)
          1
        end
        class Taker
          def spare
            take(5)
          end
        end
        Taker.new.spare
        CRYSTAL
      record.may_shadow_macro?("take", program.types["Taker"]).should be_true
    end

    context "at the boundary of an expanded call" do
      it "records the explicit receiver" do
        program, record = with_macro_record("class Taker\n  macro take(x)\n    1\n  end\nend\nTaker.take(5)")
        record.may_shadow_macro?("take", program.types["Taker"].metaclass).should be_true
      end
    end

    context "just past the boundary with no matching macro" do
      it "leaves an ordinary method call to the typed call check" do
        program, record = with_macro_record("class Taker\n  def self.take(x)\n    x\n  end\nend\nTaker.take(5)")
        record.may_shadow_macro?("take", program.types["Taker"].metaclass).should be_false
      end
    end
  end
end
