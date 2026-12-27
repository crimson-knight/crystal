require "./spec_helper"
require "../support/wasm_gc_transfer_programs"

# Exercise the lowering used by the driver with small typed expressions.
# The caller supplies the original frame and the later syntax, including
# assignments that are guarded or occur inside a later call.
class Crystal::WasmGC::Lowering
  # Returns the production decision for one pending transfer.
  def read_for_spec(frame : Frame, value : ASTNode, later : Array(ASTNode), target : Type, *,
                    site : Site = Site::Argument, intermediate : Type = value.type, result : Type = value.type,
                    observes : Bool = true, updates : Bool = false, restricted : Bool = false) : ReadChoice
    @frame = frame
    use = Transfer.new(site, intermediate, result, [Consumer.new(target, observes, updates)], restricted)
    read_choice(value, following(later, 0_u32), use)
  end

  # Runs the source diagnostic used at the transfer point.
  def delayed_home_for_spec(frame : Frame, value : ASTNode, later : Array(ASTNode), target : Type) : Bool
    @frame = frame
    use = Transfer.new(Site::Argument, value.type, value.type, [Consumer.new(target, true)])
    delayed_home?(value, following(later, 0_u32), use)
  end

  # Ask the source visitor about a proc call before argument evaluation.
  def observes_for_spec(receiver : ASTNode?, position : UInt32) : Bool
    target = Def.new("call", body: Primitive.new("proc_call"))
    reads_argument?(Call.new(receiver, "call"), target, position)
  end

  # A reference to a local can precede another write in the same loop.
  def fixed_for_spec(frame : Frame, name : String) : Bool
    @frame = frame
    fixed_local?(name)
  end

  # Record an actual indirect call whose pending payload cannot be read
  # after the next argument clears it. Its position needs a later proof.
  def indirect_for_spec(frame : Frame, value : Var, clear : Assign) : Bool
    @frame = frame
    parameter = Arg.new("pending")
    parameter.type = @program.int32
    target = Def.new("call", [parameter, Arg.new("order")], Primitive.new("proc_call"))
    call = Call.new(Var.new("callback"), "call", [value, clear] of ASTNode)
    argument_home?(call, [target], value, 0_u32)
  end

  def observe_for_spec(definition : Def) : Nil
    observe_closure(definition)
  end

  def unused_for_spec(position : UInt32) : Bool
    unused_position?(position)
  end

  def verify_indirect_for_spec : Nil
    check_unused_positions
  end

  # Feed a node class through the actual producer and effect gates. The
  # consumer uses a live payload with a known compatible representation.
  def class_for_spec(kind : ASTNode.class, site : Site) : {ReadChoice, ReadChoice}
    type = @program.union_of(@program.int32, @program.nil)
    consumer = DelayedRead::Consumer.new(site, type, type, type, observes: true, compatible: true)
    syntax = DelayedRead.syntax(kind)
    later = Accesses.new
    later.record_kind(syntax)
    {
      DelayedRead.decide(syntax.origin, Interval::Write, consumer),
      DelayedRead.decide(Origin::Composite, later.interval, consumer),
    }
  end
end

# An order is a list of up to four distinct assignments. The three high
# bits change the destination, the right hand side or the surrounding
# control flow. Iterating over copies keeps each enclosing order live.
private def each_write_edit(order : Array(UInt8), & : Array(UInt8) -> Nil) : Nil
  yield order
  available = [0_u8, 1_u8, 2_u8, 3_u8] - order.map { |write| write & 3_u8 }
  available.each do |write|
    (0_u8..order.size.to_u8).each { |position| yield order.dup.insert(position, write) }
  end
  order.size.to_u8.times do |position|
    shorter = order.dup
    removed = shorter.delete_at(position)
    yield shorter
    available.each { |write| yield shorter.dup.insert(position, write) }
    {4_u8, 8_u8, 16_u8}.each do |change|
      changed = order.dup
      changed[position] ^= change
      yield changed
    end
    order.size.to_u8.times do |destination|
      yield shorter.dup.insert(destination, removed) if position != destination
    end
  end
  order.each_permutation { |permutation| yield permutation unless permutation == order }
end

private def later_assignment(name : String, type : Crystal::Type) : Crystal::Assign
  value = Crystal::Var.new("replacement")
  value.type = type
  Crystal::Assign.new(Crystal::Var.new(name), value)
end

private def pending_frame(program : Crystal::Program, storage : Crystal::Type) : Crystal::WasmGC::Frame
  frame = Crystal::WasmGC::Frame.new(program, 0_u32)
  slot = frame.reserve
  frame.bindings["pending"] = slot
  frame.types[slot] = storage
  frame
end

describe Crystal::WasmGC::DelayedRead::Consumer do
  describe "#initialize" do
    it "preserves the observation and both types for a direct receiver" do
      type = Crystal::Program.new.int32
      site = Crystal::WasmGC::DelayedRead::Site::Receiver
      facts = Crystal::WasmGC::DelayedRead::Consumer.new(site, type, type, type, observes: true, compatible: true)
      facts.exact?.should be_true
      facts.compatible?.should be_true
      facts.tag_only?.should be_false
    end

    context "at the boundary" do
      it "retains only the tag of an ignored operand at a dispatch or yield" do
        type = Crystal::Program.new.int32
        Crystal::WasmGC::DelayedRead::Site.values.each do |site|
          facts = Crystal::WasmGC::DelayedRead::Consumer.new(site, type, type, type, observes: false, compatible: false)
          facts.tag_only?.should eq(!site.exit? && !site.handler?)
          facts.compatible?.should be_false
        end
      end
    end

    context "just past the boundary" do
      it "rejects a home when a join changes type or a block can retain the receiver" do
        program = Crystal::Program.new
        site = Crystal::WasmGC::DelayedRead::Site::Receiver
        type = program.int32
        widened = Crystal::WasmGC::DelayedRead::Consumer.new(site, type, program.object, type, observes: true, compatible: true)
        widened.exact?.should be_false
        held = Crystal::WasmGC::DelayedRead::Consumer.new(site, type, type, type, observes: true, compatible: true, in_block: true)
        held.exact?.should be_false
      end
    end
  end
end

describe Crystal::WasmGC::DelayedRead::Syntax do
  describe "#quiet?" do
    it "accepts a local read or an already computed field" do
      Crystal::WasmGC::DelayedRead::Syntax::Local.quiet?.should be_true
      Crystal::WasmGC::DelayedRead::Syntax::Field.quiet?.should be_true
    end

    context "at the boundary" do
      it "lets the visitor inspect the children of a conditional" do
        Crystal::WasmGC::DelayedRead::Syntax::Conditional.quiet?.should be_true
        Crystal::WasmGC::DelayedRead::Syntax::Sequence.quiet?.should be_true
      end
    end

    context "just past the boundary" do
      it "counts each possible writer and opaque callback as an effect" do
        {Crystal::Assign, Crystal::TypeDeclaration, Crystal::Rescue, Crystal::Yield, Crystal::Call, Crystal::Primitive}.each do |kind|
          Crystal::WasmGC::DelayedRead.syntax(kind).quiet?.should be_false
        end
      end
    end
  end

  describe "#origin" do
    it "gives a literal an independent payload" do
      Crystal::WasmGC::DelayedRead::Syntax::Literal.origin.fresh?.should be_true
    end

    context "at the boundary" do
      it "requires a getter or an ordinary call to supply its own proof" do
        Crystal::WasmGC::DelayedRead::Syntax::Call.origin.composite?.should be_true
        Crystal::WasmGC::DelayedRead::Syntax::Field.origin.composite?.should be_true
      end
    end

    context "just past the boundary" do
      it "leaves an unlisted kind without a source" do
        origin = Crystal::WasmGC::DelayedRead::Syntax::Unknown.origin
        origin.unknown?.should be_true
        origin.fresh?.should be_false
      end
    end
  end
end

describe Crystal::WasmGC::DelayedRead do
  describe ".syntax" do
    it "distinguishes a local read from the field of a receiver" do
      Crystal::WasmGC::DelayedRead.syntax(Crystal::Var).local?.should be_true
      Crystal::WasmGC::DelayedRead.syntax(Crystal::InstanceVar).field?.should be_true
    end

    context "at the boundary" do
      it "accepts a documented variable by its exact class" do
        Crystal::WasmGC::DelayedRead.syntax(Crystal::DocumentedVar).local?.should be_true
      end
    end

    context "just past the boundary" do
      it "denies a different subclass of Var even though it inherits the same visitor" do
        other = Crystal::WasmGC::DelayedRead.syntax(Crystal::MetaTypeVar)
        other.local?.should be_false
        other.unknown?.should be_true
      end
    end
  end
end

describe Crystal::WasmGC::DelayedRead do
  describe ".decide" do
    it "protects every observed location against both intervening writes at every transfer" do
      program = semantic(<<-'CRYSTAL').program
        struct Holder
          def initialize(@entry : Int32?)
          end
        end
        Holder.new(9)
        Holder.new(nil)
        CRYSTAL
      rows = Set(Crystal::WasmGC::TransferPrograms::Row).new
      count = 0_u16
      Crystal::WasmGC::TransferPrograms.each(program, program.types["Holder"]) do |row|
        count += 1_u16
        rows << row
        if row.choice.snapshot?
          (row.reads & row.writes).should eq(0_u8), "A snapshot cannot observe a location written between evaluation and use"
        elsif row.choice.home?
          row.exact.should be_true, "Both conversions must preserve the live representation"
          (row.parent & row.writes).should eq(0_u8), "A field cannot outlive replacement of its parent"
        end
      end
      count.should eq(51_840)
      Crystal::WasmGC::DelayedRead::Choice.values.each do |choice|
        rows.any? { |row| row.choice == choice }.should be_true
      end
      queries = Crystal::WasmGC::TransferPrograms.solver(rows)
      queries.lines.count("(check-sat)").should eq(8)
      if path = ENV["CRYSTAL_SPEC_WASM_GC_PROOF"]?
        File.write(path, queries)
      end
    end

    context "at the boundary" do
      it "checks every AST subclass as a producer and an intervening node at each site" do
        program = Crystal::Program.new
        compiler = Crystal::WasmGC::Lowering.new(program)
        classes = [] of Crystal::ASTNode.class
        {% for kind in Crystal::ASTNode.all_subclasses %}
          classes << {{kind}}
        {% end %}
        missing = 0_u16
        classes.each do |kind|
          syntax = Crystal::WasmGC::DelayedRead.syntax(kind)
          Crystal::WasmGC::DelayedRead::Site.values.each do |site|
            producer, interval = compiler.class_for_spec(kind, site)
            if syntax.unknown?
              producer.unproven?.should be_true, "An unlisted producer cannot establish an independent value"
              interval.unproven?.should be_true, "An unlisted effect cannot establish a quiet interval"
              missing += 1_u16
            else
              producer.snapshot?.should eq(syntax.literal?)
              interval.snapshot?.should eq(syntax.quiet?)
            end
          end
        end
        missing.should be > 0
        classes.size.should eq({{Crystal::ASTNode.all_subclasses.size}})
        classes.count { |kind| Crystal::WasmGC::DelayedRead.syntax(kind).literal? }.should eq(6)
        classes.count { |kind| Crystal::WasmGC::DelayedRead.syntax(kind).quiet? }.should eq(13)
      end

      it "retains an uncaptured parameter through a yield only while the whole body has no assignment" do
        program = Crystal::Program.new
        storage = program.union_of(program.int32, program.nil)
        compiler = Crystal::WasmGC::Lowering.new(program)
        frame = pending_frame(program, storage)
        value = Crystal::Var.new("pending", storage)
        later = [Crystal::Yield.new] of Crystal::ASTNode
        body = Crystal::Expressions.new([value, later.first] of Crystal::ASTNode)
        frame.push_target(Crystal::Def.new("run", body: body), nil, storage)
        compiler.read_for_spec(frame, value, later, program.int32).snapshot?.should be_true
        body.expressions << later_assignment("pending", program.nil)
        compiler.read_for_spec(frame, value, later, program.int32).unproven?.should be_true,
          "Yield can call code that changes a pending value"
        body.expressions.pop
        compiler.read_for_spec(frame, value, later, program.int32).snapshot?.should be_true
      end
    end

    context "just past the boundary" do
      it "requires a compatible payload even when the two conversions agree" do
        type = Crystal::Program.new.int32
        facts = Crystal::WasmGC::DelayedRead::Consumer.new(Crystal::WasmGC::DelayedRead::Site::Exit,
          type, type, type, observes: true, compatible: false)
        result = Crystal::WasmGC::DelayedRead.decide(Crystal::WasmGC::DelayedRead::Origin::Place,
          Crystal::WasmGC::DelayedRead::Interval::Write, facts)
        result.home?.should be_false
        result.snapshot?.should be_false
      end

      it "rejects a changed intermediate representation even when the final type is the original" do
        program = Crystal::Program.new
        compiler = Crystal::WasmGC::Lowering.new(program)
        storage = program.union_of(program.int32, program.nil)
        frame = pending_frame(program, storage)
        value = Crystal::Var.new("pending", storage)
        later = [later_assignment("pending", program.int32)] of Crystal::ASTNode
        Crystal::WasmGC::DelayedRead::Site.values.each do |site|
          compiler.read_for_spec(frame, value, later, storage, site: site).home?.should be_true
          compiler.read_for_spec(frame, value, later, storage, site: site, intermediate: program.object).unproven?.should be_true,
            "The intermediate type must agree with the original and final types"
          compiler.read_for_spec(frame, value, later, storage, site: site, result: program.object).unproven?.should be_true
          compiler.read_for_spec(frame, value, later, storage, site: site).home?.should be_true
        end
      end
    end
  end
end

describe Crystal::WasmGC::Lowering do
  describe "#check_unused_positions" do
    it "requires a witness and invalidates a held argument at the first later reader" do
      program = Crystal::Program.new
      compiler = Crystal::WasmGC::Lowering.new(program)
      storage = program.union_of(program.int32, program.nil)
      frame = pending_frame(program, storage)
      value = Crystal::Var.new("pending", storage)
      value.location = Crystal::Location.new("callback.cr", 3, 7)
      clear = later_assignment("pending", program.nil)
      compiler.verify_indirect_for_spec.should be_nil
      compiler.indirect_for_spec(frame, value, clear).should be_false
      error = "wasm32-gc does not support a delayed read of (Int32 | Nil) across a possible replacement"
      expect_raises(Crystal::TypeException, error) { compiler.verify_indirect_for_spec }
      parameters = [Crystal::Arg.new("value"), Crystal::Arg.new("order")]
      compiler.observe_for_spec(Crystal::Def.new("->", parameters, Crystal::Var.new("order")))
      compiler.unused_for_spec(0_u32).should be_true
      compiler.unused_for_spec(1_u32).should be_false
      compiler.unused_for_spec(2_u32).should be_false
      compiler.verify_indirect_for_spec.should be_nil
      another = Crystal::Var.new("pending", storage)
      another.location = Crystal::Location.new("callback.cr", 5, 11)
      compiler.indirect_for_spec(frame, another, clear).should be_false
      compiler.verify_indirect_for_spec.should be_nil
      compiler.observe_for_spec(Crystal::Def.new("->", parameters, Crystal::Var.new("value")))
      compiler.unused_for_spec(0_u32).should be_false
      failure = expect_raises(Crystal::TypeException, error) { compiler.verify_indirect_for_spec }
      failure.line_number.should eq(3)
      failure.column_number.should eq(7)
      compiler.observe_for_spec(Crystal::Def.new("->", parameters))
      expect_raises(Crystal::TypeException, error) { compiler.verify_indirect_for_spec }
    end

    context "at the boundary" do
      it "checks every edited closure order against each observed parameter and the fresh program" do
        program = Crystal::Program.new
        # The four original declarations have zero arguments, read the
        # first, read the second or ignore both. Edits rename a binding,
        # exchange the reads or put the read in an escaping nested proc.
        definitions = [] of Crystal::Def
        32_u8.times do |code|
          arity = code & 3_u8
          first = (code & 4_u8) == 0 ? "x" : "other"
          args = arity == 0 ? [] of Crystal::Arg : [Crystal::Arg.new(first), Crystal::Arg.new("y")]
          names = (code & 8_u8) == 0 ? {"x", "y"} : {"y", "x"}
          body = case arity
                 when 1_u8 then Crystal::Var.new(names[0])
                 when 2_u8 then Crystal::Var.new(names[1])
                 else           Crystal::Nop.new
                 end
          body = Crystal::ProcLiteral.new(Crystal::Def.new("->", body: body)) if (code & 16_u8) != 0
          definitions << Crystal::Def.new("->", args, body)
        end
        paths = 0_u32
        (0_u8..4_u8).each do |length|
          [0_u8, 1_u8, 2_u8, 3_u8].each_permutation(length.to_i32) do |start|
            each_write_edit(start) do |middle|
              each_write_edit(middle) do |order|
                paths += 1_u32
                reused = Crystal::WasmGC::Lowering.new(program)
                reused.unused_for_spec(0_u32).should be_false
                prefix = [] of UInt8
                order.each do |code|
                  prefix << code
                  reused.observe_for_spec(definitions[code])
                  fresh = Crystal::WasmGC::Lowering.new(program)
                  prefix.reverse_each { |entry| fresh.observe_for_spec(definitions[entry]) }
                  # Interpret the bindings on the raw input. A read of a
                  # renamed x belongs to the outer scope. A zero-argument
                  # closure supplies no evidence for either position.
                  witness = prefix.any? { |entry| (entry & 3_u8) != 0 }
                  reads_x = prefix.any? { |entry| {1_u8, 10_u8}.includes?(entry & 15_u8) }
                  reads_y = prefix.any? { |entry| {2_u8, 9_u8}.includes?(entry & 11_u8) }
                  reused.unused_for_spec(0_u32).should eq(witness && !reads_x),
                    "Every emitted closure must ignore the first argument"
                  reused.unused_for_spec(1_u32).should eq(witness && !reads_y),
                    "A read in a nested closure observes its captured argument"
                  reused.unused_for_spec(0_u32).should eq(fresh.unused_for_spec(0_u32))
                  reused.unused_for_spec(1_u32).should eq(fresh.unused_for_spec(1_u32))
                end
              end
            end
          end
        end
        paths.should eq(94_577)
      end
    end

    context "just past the boundary" do
      it "counts unrecognized syntax as a reader before an indirect call" do
        program = Crystal::Program.new
        compiler = Crystal::WasmGC::Lowering.new(program)
        storage = program.union_of(program.int32, program.nil)
        compiler.observe_for_spec(Crystal::Def.new("->", [Crystal::Arg.new("x")], Crystal::Primitive.new("opaque")))
        compiler.unused_for_spec(0_u32).should be_false
        compiler.unused_for_spec(UInt32::MAX).should be_false
        value = Crystal::Var.new("pending", storage)
        compiler.indirect_for_spec(pending_frame(program, storage), value, later_assignment("pending", program.nil)).should be_false
        expect_raises(Crystal::TypeException, "wasm32-gc does not support a delayed read of (Int32 | Nil) across a possible replacement") do
          compiler.verify_indirect_for_spec
        end
      end
    end
  end

  describe "#reads_argument?" do
    it "reads the directly invoked proc body at the declared argument" do
      compiler = Crystal::WasmGC::Lowering.new(Crystal::Program.new)
      args = [Crystal::Arg.new("value"), Crystal::Arg.new("order")]
      literal = Crystal::ProcLiteral.new(Crystal::Def.new("->", args, Crystal::Var.new("order")))
      compiler.observes_for_spec(literal, 0_u32).should be_false
      compiler.observes_for_spec(literal, 1_u32).should be_true
      compiler.observes_for_spec(literal, 2_u32).should be_true
    end

    context "at the boundary" do
      it "keeps the same indirect call unknown before and after either literal or a capture" do
        compiler = Crystal::WasmGC::Lowering.new(Crystal::Program.new)
        args = [Crystal::Arg.new("value")]
        reads = Crystal::ProcLiteral.new(Crystal::Def.new("->", args, Crystal::Var.new("value")))
        ignores = Crystal::ProcLiteral.new(Crystal::Def.new("->", args))
        variable = Crystal::Var.new("callback")
        [reads, ignores, ignores, reads].each do |literal|
          compiler.observes_for_spec(variable, 0_u32).should be_true
          compiler.observes_for_spec(literal, 0_u32).should eq(literal.same?(reads))
          closure = Crystal::ProcLiteral.new(Crystal::Def.new("->", args, variable))
          compiler.observes_for_spec(closure, 0_u32).should be_false
          compiler.observes_for_spec(variable, 0_u32).should be_true
        end
      end
    end

    context "just past the boundary" do
      it "requires every argument from a missing or indirect receiver" do
        compiler = Crystal::WasmGC::Lowering.new(Crystal::Program.new)
        compiler.observes_for_spec(nil, 0_u32).should be_true
        compiler.observes_for_spec(Crystal::Var.new("callback"), UInt32::MAX).should be_true
        compiler.observes_for_spec(Crystal::ProcLiteral.new, UInt32::MAX).should be_true
        compiler.unused_for_spec(UInt32::MAX).should be_false
      end
    end
  end

  describe "#fixed_local?" do
    it "checks the whole body before and after a loop write following the call" do
      program = Crystal::Program.new
      compiler = Crystal::WasmGC::Lowering.new(program)
      frame = pending_frame(program, program.int32)
      call = Crystal::Call.new(nil, "report", [Crystal::Var.new("pending")] of Crystal::ASTNode)
      body = Crystal::Expressions.new([call] of Crystal::ASTNode)
      scope = Crystal::Def.new("run", body: Crystal::While.new(Crystal::Var.new("again"), body))
      frame.push_target(scope, nil, program.nil)
      compiler.fixed_for_spec(frame, "pending").should be_true
      body.expressions << later_assignment("other", program.int32)
      compiler.fixed_for_spec(frame, "pending").should be_true
      body.expressions << later_assignment("pending", program.int32)
      compiler.fixed_for_spec(frame, "pending").should be_false
      body.expressions.pop
      compiler.fixed_for_spec(frame, "pending").should be_true
      body.expressions.first.should be(call)
      frame.captured_slots[frame.slot("pending")] = 0_u32
      compiler.fixed_for_spec(frame, "pending").should be_false
    end

    context "at the boundary" do
      it "skips call and loop targets and stops at a block with no binding owner" do
        program = Crystal::Program.new
        compiler = Crystal::WasmGC::Lowering.new(program)
        frame = pending_frame(program, program.int32)
        value = Crystal::Var.new("pending")
        frame.push_target(Crystal::Def.new("run", body: value), nil, program.nil)
        compiler.fixed_for_spec(frame, "pending").should be_true
        frame.push_target(Crystal::Call.new(nil, "report"), nil, program.nil)
        compiler.fixed_for_spec(frame, "pending").should be_true
        frame.push_target(Crystal::While.new(Crystal::Var.new("again"), value), nil, program.nil)
        compiler.fixed_for_spec(frame, "pending").should be_true
        block = Crystal::Block.new
        frame.push_target(block, nil, program.nil)
        compiler.fixed_for_spec(frame, "pending").should be_false
        frame.list_of_targets.pop.node.should be(block)
        compiler.fixed_for_spec(frame, "pending").should be_true
      end

      it "uses only the owning block and rechecks its body after a write" do
        program = Crystal::Program.new
        compiler = Crystal::WasmGC::Lowering.new(program)
        frame = pending_frame(program, program.int32)
        value = Crystal::Var.new("pending")
        block = Crystal::Block.new(body: value)
        frame.push_target(block, nil, program.nil)
        variables = Crystal::MetaVars.new
        frame.variables = variables
        compiler.fixed_for_spec(frame, "pending").should be_false
        local = Crystal::MetaVar.new("pending", program.int32)
        variables["pending"] = local
        local.context = Crystal::Block.new(body: value)
        compiler.fixed_for_spec(frame, "pending").should be_false,
          "Only the block that owns a binding can prove it stable"
        local.context = block
        compiler.fixed_for_spec(frame, "pending").should be_true
        block.body = later_assignment("pending", program.int32)
        compiler.fixed_for_spec(frame, "pending").should be_false,
          "A write in the owning block invalidates the previous proof"
        block.body = value
        compiler.fixed_for_spec(frame, "pending").should be_true
      end

      it "distinguishes declaration and rescue without a write from a binding" do
        program = Crystal::Program.new
        compiler = Crystal::WasmGC::Lowering.new(program)
        storage = program.union_of(program.int32, program.nil)
        frame = pending_frame(program, storage)
        value = Crystal::Var.new("pending", storage)
        declaration = Crystal::TypeDeclaration.new(value, Crystal::Path.new("Int32"))
        handler = Crystal::Rescue.new
        body = Crystal::Expressions.new([declaration, handler] of Crystal::ASTNode)
        frame.push_target(Crystal::Def.new("run", body: body), nil, program.nil)
        compiler.fixed_for_spec(frame, "pending").should be_true
        declaration.value = Crystal::Var.new("absent", program.nil)
        compiler.fixed_for_spec(frame, "pending").should be_false
        compiler.read_for_spec(frame, value, [declaration] of Crystal::ASTNode, program.int32).unproven?.should be_true
        declaration.value = nil
        compiler.fixed_for_spec(frame, "pending").should be_true
        handler.name = "pending"
        compiler.fixed_for_spec(frame, "pending").should be_false, "A rescue binding writes the enclosing local"
        compiler.read_for_spec(frame, value, [handler] of Crystal::ASTNode, program.int32).unproven?.should be_true
        handler.name = nil
        compiler.fixed_for_spec(frame, "pending").should be_true
      end
    end

    context "just past the boundary" do
      it "keeps a missing scope or an opaque body unproven" do
        program = Crystal::Program.new
        frame = pending_frame(program, program.int32)
        compiler = Crystal::WasmGC::Lowering.new(program)
        compiler.fixed_for_spec(frame, "pending").should be_false
        frame.push_target(Crystal::Def.new("run", body: Crystal::Primitive.new("opaque")), nil, program.nil)
        compiler.fixed_for_spec(frame, "pending").should be_false
      end
    end
  end

  describe "#read_choice" do
    it "keeps a snapshot for an undisturbed place or an unused payload" do
      program = Crystal::Program.new
      compiler = Crystal::WasmGC::Lowering.new(program)
      storage = program.union_of(program.int32, program.nil)
      frame = pending_frame(program, storage)
      value = Crystal::Var.new("pending")
      value.type = storage
      compiler.read_for_spec(frame, value, [] of Crystal::ASTNode, program.int32).snapshot?.should be_true
      later = [later_assignment("pending", program.nil)] of Crystal::ASTNode
      compiler.read_for_spec(frame, value, later, program.int32, observes: false).snapshot?.should be_true
      compiler.read_for_spec(frame, value, later, program.int32).unproven?.should be_true
    end

    context "at the boundary" do
      it "distinguishes a field, a getter, a conditional and a dispatched getter under the same writes" do
        program = semantic(<<-'CRYSTAL').program
          struct Amount
            def initialize(@units : Int32)
            end
          end
          struct Count
            def initialize(@value : Int32)
            end
          end
          class Container
            def initialize(@entry : Amount | Count)
            end
          end
          Container.new(Amount.new(1))
          Container.new(Count.new(2))
          CRYSTAL
        owner = program.types["Container"]
        amount = program.types["Amount"]
        storage = owner.lookup_instance_var("@entry").type
        frame = Crystal::WasmGC::Frame.new(owner, 0_u32)
        field = Crystal::InstanceVar.new("@entry")
        field.type = storage
        getter = Crystal::Def.new("entry", body: field)
        getter.owner = owner
        getter.type = storage
        call = Crystal::Call.new(Crystal::Var.new("container"), "entry")
        call.type = storage
        call.target_defs = [getter]
        choice = Crystal::If.new(Crystal::Var.new("flag"), field, call)
        choice.type = storage
        dispatched = Crystal::Call.new(Crystal::Var.new("container"), "entry")
        dispatched.type = storage
        alternative = Crystal::Def.new("entry", body: field)
        alternative.type = storage
        alternative.owner = owner
        dispatched.target_defs = [getter, alternative]
        same_field = Crystal::Assign.new(Crystal::InstanceVar.new("@entry"), field)
        different_field = Crystal::Assign.new(Crystal::InstanceVar.new("@other"), field)
        invoke = Crystal::Call.new(nil, "update")
        compiler = Crystal::WasmGC::Lowering.new(program)
        [field, call, choice, dispatched].each do |expression|
          compiler.read_for_spec(frame, expression, [different_field] of Crystal::ASTNode, amount).snapshot?.should be_true,
            "Writing an unrelated field leaves a saved selection alone"
          [same_field, invoke].each do |writer|
            later = [writer] of Crystal::ASTNode
            if expression.same?(dispatched)
              compiler.read_for_spec(frame, expression, later, amount).unproven?.should be_true,
                "A getter with multiple targets cannot name one concrete field across a possible write"
            else
              compiler.read_for_spec(frame, expression, later, amount, updates: true).home?.should be_true,
                "A single field selection keeps a writable home across a compatible replacement"
              compiler.read_for_spec(frame, expression, later, amount, observes: false).snapshot?.should be_true,
                "An unused field payload needs only the original tag"
              compiler.read_for_spec(frame, expression, later, amount, restricted: true).unproven?.should be_true,
                "A restricted transfer cannot promise the original field after a possible change"
            end
          end
        end
      end

      it "allows a read of matching reference fields but refuses a write through a detached copy" do
        program = semantic(<<-'CRYSTAL').program
          struct Label
            def initialize(@text : String)
            end
          end
          struct AliasLabel
            def initialize(@value : String)
            end
          end
          Label.new("first")
          AliasLabel.new("second")
          CRYSTAL
        label = program.types["Label"]
        other = program.types["AliasLabel"]
        storage = program.union_of(label, other)
        frame = pending_frame(program, storage)
        value = Crystal::Var.new("pending")
        value.type = storage
        compiler = Crystal::WasmGC::Lowering.new(program)
        later = [later_assignment("pending", other)] of Crystal::ASTNode
        compiler.read_for_spec(frame, value, later, label).home?.should be_true,
          "Reading a rebuilt view can use the current reference"
        compiler.read_for_spec(frame, value, later, label, updates: true).unproven?.should be_true,
          "A write through a temporary view would miss the live reference field"
      end

      it "compares each edited write sequence with its original syntax and with a fresh lowering" do
        program = semantic(<<-'CRYSTAL').program
          struct Original
            def initialize(@units : Int32)
            end
          end
          struct Peer
            def initialize(@tens : Int32)
            end
          end
          struct Wider
            def initialize(@units : Int64)
            end
          end
          Original.new(1)
          Peer.new(2)
          Wider.new(3_i64)
          CRYSTAL
        original = program.types["Original"]
        peer = program.types["Peer"]
        wider = program.types["Wider"]
        storage = program.union_of([original, peer, wider, program.nil] of Crystal::Type) || raise "Missing input types"
        frame = pending_frame(program, storage)
        pending = Crystal::Var.new("pending")
        pending.type = storage
        compiler = Crystal::WasmGC::Lowering.new(program)
        writes = [] of Crystal::ASTNode
        # Originals and peers both carry exactly one Int32. The two
        # other inputs have either a wider field or no field at all.
        members = [original, peer, wider, program.nil] of Crystal::Type
        32_u8.times do |code|
          name = (code & 4_u8) == 0 ? "pending" : "unrelated"
          source = code & 3_u8
          source ^= 2_u8 if (code & 8_u8) != 0
          assignment = later_assignment(name, members[source])
          writes << ((code & 16_u8) == 0 ? assignment : Crystal::If.new(Crystal::Var.new("flag"), assignment))
        end

        starts = 0_u8
        changes = 0_u16
        paths = 0_u32
        (0_u8..4_u8).each do |length|
          [0_u8, 1_u8, 2_u8, 3_u8].each_permutation(length.to_i32) do |initial|
            starts += 1_u8
            first = initial.map { |code| writes[code] }
            before = compiler.read_for_spec(frame, pending, first, original, updates: true)
            each_write_edit(initial) do |middle|
              changes += 1_u16
              next_writes = middle.map { |code| writes[code] }
              during = compiler.read_for_spec(frame, pending, next_writes, original, updates: true)
              each_write_edit(middle) do |final|
                paths += 1_u32
                expressions = final.map { |code| writes[code] }
                actual = compiler.read_for_spec(frame, pending, expressions, original, updates: true)
                fresh = Crystal::WasmGC::Lowering.new(program)
                actual.should eq(fresh.read_for_spec(pending_frame(program, storage), pending, expressions, original, updates: true)),
                  "A previous layout registration cannot change the next pending transfer"
                last = nil
                final.each { |code| last = code if (code & 4_u8) == 0 }
                # The raw single-Int32 writes are 0, 1, 10 and 11. A
                # guarded write may leave any member, including Nil.
                case last
                when nil
                  actual.snapshot?.should be_true, "An unrelated assignment leaves the evaluated value intact"
                when 0_u8, 1_u8, 10_u8, 11_u8
                  actual.home?.should be_true, "The last certain single-Int32 assignment supplies the writable payload"
                else
                  actual.unproven?.should be_true, "A wider, absent or uncertain payload cannot back a writable Int32 receiver"
                end
              end
              compiler.read_for_spec(frame, pending, next_writes, original, updates: true).should eq(during),
                "Revisiting the middle sequence restores its own last write"
            end
            compiler.read_for_spec(frame, pending, first, original, updates: true).should eq(before),
              "Revisiting the outer sequence preserves its original decision"
          end
        end
        starts.should eq(65)
        changes.should eq(2_317)
        paths.should eq(94_577)
      end
    end

    context "just past the boundary" do
      it "treats an intervening call as a possible writer only after capture" do
        program = Crystal::Program.new
        storage = program.union_of(program.int32, program.nil)
        frame = pending_frame(program, storage)
        value = Crystal::Var.new("pending")
        value.type = storage
        later = [Crystal::Call.new(nil, "replace")] of Crystal::ASTNode
        compiler = Crystal::WasmGC::Lowering.new(program)
        compiler.read_for_spec(frame, value, later, program.int32).snapshot?.should be_true
        frame.captured_slots[frame.slot("pending")] = 0_u32
        compiler.read_for_spec(frame, value, later, program.int32).unproven?.should be_true,
          "A call can clear a captured value even without a visible assignment"
        compiler.read_for_spec(frame, value, later, program.int32, observes: false).snapshot?.should be_true
        compiler.read_for_spec(frame, value, later, program.int32, restricted: true).unproven?.should be_true
        value.location = Crystal::Location.new("capture.cr", 4, 7)
        error = expect_raises(Crystal::TypeException, /does not support a delayed read of .* across a possible replacement/) do
          compiler.delayed_home_for_spec(frame, value, later, program.int32)
        end
        error.line_number.should eq(4)
        error.column_number.should eq(7)
      end
    end
  end
end
