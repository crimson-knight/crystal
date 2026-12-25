require "../../spec_helper"

private def variable(*types : Crystal::Type) : Crystal::MetaVar
  variable = Crystal::MetaVar.new("x")
  types.each_with_index { |type, index| variable.bind_to(Crystal::MetaVar.new("x#{index}", type)) }
  variable
end

describe Crystal::TypeLimitedNode do
  describe "#update" do
    it "has the types of the node that are allowed" do
      program = Crystal::Program.new
      limited = Crystal::TypeLimitedNode.new(variable(program.int32, program.string), variable(program.int32))
      limited.type.should eq(program.int32)
    end

    it "follows a type that either side gains later" do
      program = Crystal::Program.new
      node, allowed = variable(program.int32), variable(program.int32)
      limited = Crystal::TypeLimitedNode.new(node, allowed)
      allowed.bind_to(variable(program.string))
      limited.type.should eq(program.int32)
      node.bind_to(variable(program.string))
      limited.type.should eq(program.type_merge([program.int32, program.string] of Crystal::Type))
    end

    context "at the boundary, where the node merged an allowed type with another" do
      it "keeps the allowed tuple" do
        program = Crystal::Program.new
        numbers = program.tuple_of([program.int32, program.int32] of Crystal::Type)
        strings = program.tuple_of([program.string, program.string] of Crystal::Type)
        node = variable(numbers, strings)
        node.type.should_not eq(numbers)
        Crystal::TypeLimitedNode.new(node, variable(numbers)).type.should eq(numbers)
      end
    end

    context "just past the boundary, where no type of the node can be the allowed one" do
      it "leaves the allowed type out" do
        program = Crystal::Program.new
        limited = Crystal::TypeLimitedNode.new(variable(program.int32, program.char), variable(program.int32, program.string))
        limited.type.should eq(program.int32)
        limited.type.includes_type?(program.string).should be_false
      end
    end

    it "has no type until both sides have one" do
      program = Crystal::Program.new
      allowed = Crystal::MetaVar.new("x")
      limited = Crystal::TypeLimitedNode.new(variable(program.int32), allowed)
      limited.type?.should be_nil
      allowed.bind_to(variable(program.int32))
      limited.type.should eq(program.int32)
    end
  end

  describe "#replace_dependency" do
    it "reads the types of the new node" do
      program = Crystal::Program.new
      node = variable(program.int32)
      limited = Crystal::TypeLimitedNode.new(node, variable(program.int32, program.string))
      limited.replace_dependency(node, variable(program.string))
      limited.update
      limited.type.should eq(program.string)
    end

    context "at the boundary, where the allowed side is replaced" do
      it "reads the allowed types of the new node" do
        program = Crystal::Program.new
        allowed = variable(program.int32)
        limited = Crystal::TypeLimitedNode.new(variable(program.int32, program.string), allowed)
        limited.replace_dependency(allowed, variable(program.string))
        limited.update
        limited.type.should eq(program.string)
      end
    end

    context "just past the boundary, with a node it does not depend on" do
      it "changes nothing" do
        program = Crystal::Program.new
        stranger, replacement = variable(program.string), variable(program.string)
        limited = Crystal::TypeLimitedNode.new(variable(program.int32), variable(program.int32))
        limited.replace_dependency(stranger, replacement)
        limited.update
        limited.type.should eq(program.int32)
        limited.dependencies.any?(&.same?(replacement)).should be_false
      end
    end
  end
end

describe Crystal::Transformer do
  # collar: none, it returns every limited node as it is, so there is no edge
  describe "#transform" do
    it "returns a limited node as it is" do
      program = Crystal::Program.new
      limited = Crystal::TypeLimitedNode.new(variable(program.int32), variable(program.int32))
      limited.transform(Crystal::Transformer.new).should be(limited)
    end
  end
end
