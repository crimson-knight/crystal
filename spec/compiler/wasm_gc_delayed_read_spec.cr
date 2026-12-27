require "./spec_helper"

# Exercise the lowering used by the driver with small typed expressions.
# The caller supplies the original frame and the later syntax, including
# assignments that are guarded or occur inside a later call.
class Crystal::WasmGC::Lowering
  # Returns the production decision for one pending transfer.
  def read_for_spec(frame : Frame, value : ASTNode, later : Array(ASTNode), target : Type,
                    *, observes : Bool = true, updates : Bool = false, restricted : Bool = false) : ReadChoice
    @frame = frame
    read_choice(value, following(later, 0_u32), [Consumer.new(target, observes, updates)], restricted: restricted)
  end

  # Runs the source diagnostic used at the transfer point.
  def delayed_home_for_spec(frame : Frame, value : ASTNode, later : Array(ASTNode), target : Type) : Bool
    @frame = frame
    delayed_home?(value, following(later, 0_u32), [Consumer.new(target, true)])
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

describe Crystal::WasmGC::Frame do
  describe "#record_proc_assignment" do
    it "leaves a different slot alone when the first one is reassigned" do
      frame = Crystal::WasmGC::Frame.new(Crystal::Program.new, 0_u32)
      first = frame.reserve
      second = frame.reserve
      held = Crystal::ProcLiteral.new
      frame.record_proc_assignment(first, Crystal::ProcLiteral.new)
      frame.record_proc_assignment(second, held)
      frame.record_proc_assignment(first, held)
      frame.known_proc_literal(first).should be_nil
      frame.known_proc_literal(second).should be(held)
    end

    context "at the boundary" do
      it "records a first assignment at the last representable index" do
        frame = Crystal::WasmGC::Frame.new(Crystal::Program.new, UInt32::MAX)
        slot = frame.reserve
        slot.should eq(UInt32::MAX)
        frame.known_proc_literal(slot).should be_nil
        literal = Crystal::ProcLiteral.new
        frame.record_proc_assignment(slot, literal)
        frame.known_proc_literal(slot).should be(literal)
      end
    end

    context "just past the boundary" do
      it "leaves the last assignment intact if allocating the next slot overflows" do
        frame = Crystal::WasmGC::Frame.new(Crystal::Program.new, UInt32::MAX)
        last = frame.reserve
        held = Crystal::ProcLiteral.new
        frame.record_proc_assignment(last, held)
        expect_raises(OverflowError) { frame.record_proc_assignment(frame.reserve, held) }
        frame.known_proc_literal(last).should be(held)
        frame.known_proc_literal(0_u32).should be_nil
      end
    end
  end

  describe "#known_proc_literal" do
    it "keeps the first direct assignment until the same slot is written again" do
      frame = Crystal::WasmGC::Frame.new(Crystal::Program.new, 0_u32)
      slot = frame.reserve
      literal = Crystal::ProcLiteral.new
      frame.known_proc_literal(slot).should be_nil
      frame.record_proc_assignment(slot, literal)
      frame.known_proc_literal(slot).should be(literal)
      frame.record_proc_assignment(slot, literal)
      frame.known_proc_literal(slot).should be_nil
    end

    context "at the boundary" do
      it "checks every four-write history and capture point against the original right hand sides" do
        program = Crystal::Program.new
        first = Crystal::ProcLiteral.new
        second = Crystal::ProcLiteral.new
        inputs = [first, second, Crystal::Var.new("alias"), first] of Crystal::ASTNode
        cases = 0_u16
        [0_u8, 1_u8, 2_u8, 3_u8].each_repeated_permutation(4) do |sequence|
          5_u8.times do |capture|
            frame = Crystal::WasmGC::Frame.new(program, 0_u32)
            slot = frame.reserve
            other = frame.reserve
            writes = [] of UInt8
            4_u8.times do |position|
              if position == capture
                frame.captured_slots[slot] = 0_u32
                frame.known_proc_literal(slot).should be_nil, "A captured cell can be changed by another caller"
              end
              input = sequence[position]
              destination = input == 3_u8 ? other : slot
              frame.record_proc_assignment(destination, inputs[input])
              writes << input unless input == 3_u8
              expected = if position < capture
                           case writes
                           when [0_u8] then first
                           when [1_u8] then second
                           end
                         end
              frame.known_proc_literal(slot).should be(expected),
                "Only one direct literal write to an uncaptured slot identifies the callee"
              cases += 1_u16
            end
          end
        end
        cases.should eq(5_120)
      end
    end

    context "just past the boundary" do
      it "keeps a nonliteral first assignment unknown when a later assignment is a literal" do
        frame = Crystal::WasmGC::Frame.new(Crystal::Program.new, 0_u32)
        slot = frame.reserve
        frame.record_proc_assignment(slot, Crystal::Var.new("from_elsewhere"))
        frame.known_proc_literal(slot).should be_nil
        frame.record_proc_assignment(slot, Crystal::ProcLiteral.new)
        frame.known_proc_literal(slot).should be_nil
      end
    end
  end
end

describe Crystal::WasmGC::Lowering do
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
