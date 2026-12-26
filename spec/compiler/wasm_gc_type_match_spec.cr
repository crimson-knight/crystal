require "./spec_helper"

# These checks need the compiler's actual type graph. Keep the standalone
# guest suite independent of a second copy of the compiler and LLVM.
describe Crystal::WasmGC::TypePlanner do
  describe "#payload_index" do
    it "reserves one payload but distinct tags for scalar structs in a mixed slot" do
      program = semantic(<<-'CRYSTAL').program
        struct Present
          def initialize(@first : Int32)
          end
        end
        struct Replacement
          def initialize(@last : Int32)
          end
        end
        Present.new(1)
        Replacement.new(8)
        CRYSTAL
      first = program.types["Present"]
      last = program.types["Replacement"]
      program.union_of(first, last)
      builder = Crystal::WasmGC::ModuleBuilder.new
      plan = Crystal::WasmGC::TypePlanner.new(program, builder)
      before = builder.encode
      plan.payload_index(first).should be_nil
      plan.payload_index(last).should be_nil
      builder.encode.should eq(before)
      initial_tag = plan.index(first)
      payload = plan.payload_index(first)
      payload.should_not be_nil
      plan.payload_index(last).should be_nil
      plan.index(last).should_not eq(initial_tag)
      plan.payload_index(last).should eq(payload)
      after = builder.encode
      plan.index(first).should eq(initial_tag)
      plan.payload_index(first).should eq(payload)
      builder.encode.should eq(after)
    end

    context "at the boundary" do
      it "keeps a scalar struct inline when the other member is a reference" do
        program = semantic(<<-'CRYSTAL').program
          struct Reading
            def initialize(@value : UInt8)
            end
          end
          Reading.new(1_u8)
          CRYSTAL
        value = program.types["Reading"]
        program.union_of(value, program.string)
        plan = Crystal::WasmGC::TypePlanner.new(program, Crystal::WasmGC::ModuleBuilder.new)
        plan.index(value)
        plan.payload_index(value).should be_nil
      end
    end

    context "just past the boundary" do
      it "leaves non-scalar fields inline in both alternatives" do
        program = semantic(<<-'CRYSTAL').program
          struct Title
            def initialize(@word : String)
            end
          end
          struct Author
            def initialize(@first_name : String)
            end
          end
          Title.new("hello")
          Author.new("Seth")
          CRYSTAL
        first = program.types["Title"]
        last = program.types["Author"]
        program.union_of(first, last)
        plan = Crystal::WasmGC::TypePlanner.new(program, Crystal::WasmGC::ModuleBuilder.new)
        plan.index(first)
        plan.index(last)
        plan.payload_index(first).should be_nil
        plan.payload_index(last).should be_nil
      end
    end
  end

  describe "#match" do
    it "distinguishes an exact match, an impossible signature and a partial union" do
      program = Crystal::Program.new
      plan = Crystal::WasmGC::TypePlanner.new(program, Crystal::WasmGC::ModuleBuilder.new)
      number = program.proc_of(program.int32)
      discard = program.proc_of(program.nil)
      either = program.union_of(number, discard)
      accepts = Crystal::WasmGC::TypePlanner::ConstantMatch::Always
      rejects = Crystal::WasmGC::TypePlanner::ConstantMatch::Never
      plan.match(number, number).should eq(accepts)
      plan.match(number, discard).should eq(rejects)
      plan.match(discard, number).should eq(rejects)
      plan.match(number, either).should eq(accepts)
      plan.match(either, discard).should eq([discard])
      plan.match(either, program.int32).should eq(rejects)
      plan.match(program.nilable(program.int32), program.nil).should eq([program.nil])
      plan.match(program.int32, program.uint32).should eq(rejects)
    end

    context "at the boundary" do
      it "keeps a base layout and expands a class family or module to its concrete instances" do
        program = semantic(<<-'CRYSTAL').program
          module Reading(T)
          end
          class Parent
          end
          class Leaf(T) < Parent
            include Reading(T)
          end
          class Neighbor < Parent
          end
          Leaf(Int32).new
          Leaf(String).new
          Neighbor.new
          CRYSTAL
        plan = Crystal::WasmGC::TypePlanner.new(program, Crystal::WasmGC::ModuleBuilder.new)
        first = program.generic_class("Leaf", program.int32)
        second = program.generic_class("Leaf", program.string)
        marker = program.generic_module("Reading", program.int32)
        other = program.types["Neighbor"]
        accepts = Crystal::WasmGC::TypePlanner::ConstantMatch::Always
        rejects = Crystal::WasmGC::TypePlanner::ConstantMatch::Never
        plan.match(first, program.types["Parent"]).should eq(accepts)
        plan.match(first, marker).should eq(accepts)
        plan.match(second, marker).should eq(rejects)
        plan.match(program.union_of(first, second), program.types["Leaf"]).should eq(accepts)
        plan.match(program.union_of(first, other), program.types["Leaf"]).should eq([first])
        plan.storage(marker).should eq(0x6d_u8)
        plan.storage(program.types["Leaf"]).should eq(0x6d_u8)
      end
    end

    context "just past the boundary" do
      it "refuses types without a single heap layout before consuming any type index" do
        program = semantic(<<-'CRYSTAL').program
          module Marker
          end
          module Source(T)
          end
          class Entry(T)
          end
          lib ExternalMethods
            fun ping : Int32
          end
          CRYSTAL
        builder = Crystal::WasmGC::ModuleBuilder.new
        plan = Crystal::WasmGC::TypePlanner.new(program, builder)
        root = plan.index(program.object)
        before = builder.encode
        plan.storage(program.types["ExternalMethods"]).should eq(0x6d_u8)
        builder.encode.should eq(before)
        list_of_types = [
          program.union_of(program.int32, program.string),
          program.types["Marker"],
          program.generic_module("Source", program.int32),
          program.types["Entry"],
          program.types["ExternalMethods"],
          program.int32.metaclass,
        ] of Crystal::Type
        list_of_types.each do |type|
          expect_raises(Crystal::WasmGC::Unsupported, /one heap layout/) { plan.index(type) }
          builder.encode.should eq(before)
          plan.index(program.object).should eq(root)
        end
        builder.reserve_type.should eq(root + 1_u32)
      end
    end
  end
end
