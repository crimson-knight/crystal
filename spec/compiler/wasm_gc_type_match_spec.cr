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

  describe "abstract sibling registration" do
    it "shares the scalar layout only after registering a child of a fieldless parent" do
      program = semantic(<<-'CRYSTAL').program
        abstract struct Reading
        end
        struct Units < Reading
          def initialize(@units : Int32)
          end
        end
        struct Tens < Reading
          def initialize(@tens : Int32)
          end
        end
        Units.new(1)
        Tens.new(8)
        CRYSTAL
      parent = program.types["Reading"]
      units = program.types["Units"]
      tens = program.types["Tens"]
      builder = Crystal::WasmGC::ModuleBuilder.new
      plan = Crystal::WasmGC::TypePlanner.new(program, builder)
      parent_tag = plan.index(parent)
      plan.payload_index(parent).should be_nil
      plan.payload_index(units).should be_nil
      plan.payload_index(tens).should be_nil

      first_tag = plan.index(units)
      first_tag.should_not eq(parent_tag)
      fields = plan.payload_index(units)
      fields.should_not be_nil
      plan.payload_index(tens).should be_nil
      first_layout = builder.encode
      plan.index(units).should eq(first_tag)
      builder.encode.should eq(first_layout)

      last_tag = plan.index(tens)
      last_tag.should_not eq(first_tag)
      last_tag.should_not eq(parent_tag)
      plan.payload_index(tens).should eq(fields)
      final_layout = builder.encode
      final_layout.should_not eq(first_layout)
      plan.index(parent).should eq(parent_tag)
      plan.index(units).should eq(first_tag)
      plan.index(tens).should eq(last_tag)
      plan.payload_index(units).should eq(fields)
      plan.payload_index(parent).should be_nil
      builder.encode.should eq(final_layout)
    end

    it "keeps the first inherited field inline through both child registrations" do
      program = semantic(<<-'CRYSTAL').program
        abstract struct Reading
          def initialize(@number : Int32)
          end
        end
        struct Units < Reading
        end
        struct Tens < Reading
        end
        Units.new(1)
        Tens.new(8)
        CRYSTAL
      parent = program.types["Reading"]
      units = program.types["Units"]
      tens = program.types["Tens"]
      builder = Crystal::WasmGC::ModuleBuilder.new
      plan = Crystal::WasmGC::TypePlanner.new(program, builder)
      parent_tag = plan.index(parent)
      plan.field_index(parent, "@number").should eq(0_u32)
      plan.payload_index(units).should be_nil
      first_tag = plan.index(units)
      plan.payload_index(units).should be_nil
      plan.field_index(units, "@number").should eq(0_u32)
      plan.index(tens).should_not eq(first_tag)
      plan.payload_index(tens).should be_nil
      plan.field_index(tens, "@number").should eq(0_u32)
      plan.index(parent).should eq(parent_tag)
      plan.index(units).should eq(first_tag)
      plan.payload_index(units).should be_nil
    end
  end
end

describe Crystal::WasmGC::SemanticChecks do
  describe ".check_layout" do
    it "agrees with integer storage for the largest scalar widths" do
      program = Crystal::Program.new
      plan = Crystal::WasmGC::TypePlanner.new(program, Crystal::WasmGC::ModuleBuilder.new)
      {program.int64, program.uint64}.each do |word|
        plan.storage(word).should eq(0x7e_u8)
        Crystal::WasmGC::SemanticChecks.check_layout(Crystal::SizeOf.new(Crystal::Var.new("word")), word).should be_nil
      end
    end

    context "at the boundary" do
      it "accepts both size and alignment at eight bytes" do
        program = Crystal::Program.new
        Crystal::WasmGC::SemanticChecks.check_layout(Crystal::SizeOf.new(Crystal::Var.new("word")), program.uint64).should be_nil
        Crystal::WasmGC::SemanticChecks.check_layout(Crystal::AlignOf.new(Crystal::Var.new("word")), program.uint64).should be_nil
      end
    end

    context "just past the boundary" do
      it "refuses the ninth byte, both native wide words and an unresolved query" do
        program = Crystal::Program.new
        plan = Crystal::WasmGC::TypePlanner.new(program, Crystal::WasmGC::ModuleBuilder.new)
        # There is no nine-byte source type. Put one directly at the
        # boundary shared by the front end and the storage planner.
        ninth = Crystal::IntegerType.new(program, program, "Word72", program.int, 9, 10, :u128)
        {ninth, program.int128, program.uint128}.each do |word|
          expect_raises(Crystal::WasmGC::Unsupported, "#{word} (unsupported number)") { plan.storage(word) }
          message = "wasm32-gc does not support the memory layout of #{word}"
          expect_raises(Crystal::TypeException, message) do
            Crystal::WasmGC::SemanticChecks.check_layout(Crystal::SizeOf.new(Crystal::Var.new("word")), word)
          end
          expect_raises(Crystal::TypeException, message) do
            Crystal::WasmGC::SemanticChecks.check_layout(Crystal::AlignOf.new(Crystal::Var.new("word")), word)
          end
        end
        expect_raises(Crystal::TypeException, "wasm32-gc does not support the memory layout of missing") do
          Crystal::WasmGC::SemanticChecks.check_layout(Crystal::SizeOf.new(Crystal::Var.new("missing")), nil)
        end
      end
    end
  end

  describe ".check_query" do
    it "checks the library family for every receiver before answering a runtime or macro query" do
      program = semantic(<<-'CRYSTAL').program
        class String
          def bytesize : Int32
            0
          end
          def wasm_bytes : Nil
          end
          class Builder
          end
        end
        class Output < String::Builder
        end
        class Application
          def wasm_bytes : Nil
          end
        end
        struct Record
        end
        nil
        CRYSTAL
      # The column lists the queries for which the frontend has enough
      # information to answer either true or false. A local method with
      # the same spelling as a managed helper is an application method.
      receivers = [
        {program.string, %w(finalize bytesize call)},
        {program.int32, %w(finalize bytesize)},
        {program.char, %w(finalize)},
        {program.types["Output"], %w(finalize)},
        {program.types["Application"], %w(finalize bytesize call wasm_bytes absent)},
        {program.types["Record"], %w(finalize bytesize call wasm_bytes absent)},
      ]
      cases = 0_u8
      receivers.each do |receiver, answerable|
        %w(finalize bytesize call wasm_bytes absent inspect to_s).each do |name|
          {false, true}.each do |compile_time|
            node = Crystal::Var.new("receiver")
            node.location = Crystal::Location.new("query.cr", 3, 8)
            refused = false
            begin
              Crystal::WasmGC::SemanticChecks.check_query(node, receiver, name, program, macro_query: compile_time)
            rescue error : Crystal::TypeException
              refused = true
              query = compile_time ? "has_method?" : "responds_to?"
              error.line_number.should eq(3)
              error.column_number.should eq(8)
              (error.message || "").should contain("wasm32-gc does not support #{query}(:#{name}) on #{receiver}")
            end
            refused.should eq(!answerable.includes?(name)),
              "A method query must respect its receiver's native ancestors and its own declarations"
            cases += 1_u8
          end
        end
      end
      cases.should eq(84)
    end

    context "at the boundary" do
      it "accepts the two resolved answers for a String or integer receiver" do
        program = semantic("class String\n  def bytesize : Int32\n    0\n  end\nend").program
        receiver = program.union_of(program.string, program.int32)
        Crystal::WasmGC::SemanticChecks.check_query(Crystal::Var.new("value"), receiver, "bytesize", program, macro_query: false).should be_nil
      end
    end

    context "just past the boundary" do
      it "refuses a union if even one member lacks its native bytesize" do
        program = Crystal::Program.new
        receiver = program.union_of(program.int32, program.char)
        expect_raises(Crystal::TypeException, /does not support has_method\?\(:bytesize\) on Char/) do
          Crystal::WasmGC::SemanticChecks.check_query(Crystal::Var.new("value"), receiver, "bytesize", program, macro_query: true)
        end
      end
    end
  end
end
