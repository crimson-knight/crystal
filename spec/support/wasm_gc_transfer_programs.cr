# crystal: strict
require "../compiler/spec_helper"

# Compiled with the compiler spec suite. Each input pairs an actual typed
# program with its raw memory locations. The interpreter uses only these
# locations. It shares no reachability or conversion code with lowering.
module Crystal::WasmGC::TransferPrograms
  private LOCAL  =  1_u8
  private CELL   =  2_u8
  private FIELD  =  4_u8
  private MEMBER =  8_u8
  private PARENT = 16_u8
  private OTHER  = 32_u8
  private ALL    = LOCAL | CELL | FIELD | MEMBER | PARENT | OTHER

  # The storage supplying one expression, including a containing struct.
  private record Source, expression : ASTNode, reads : UInt8, parent : UInt8 = 0_u8
  # Each bit records a possible write during one step of the program.
  private record Event, expression : ASTNode, writes : UInt8

  # The same rows feed the in-memory walk and the solver questions.
  record Row, reads : UInt8, parent : UInt8, writes : UInt8, exact : Bool, choice : DelayedRead::Choice do
    # Encode the raw addresses and observed result, never a second
    # implementation of the compiler's policy.
    def emit(io : IO) : Nil
      io << "(and (= reads (_ bv" << reads << " 8)) (= parent (_ bv" << parent << " 8)) "
      io << "(= writes (_ bv" << writes << " 8)) (= exact " << exact << ") "
      io << "(= answer (_ bv" << choice.value << " 8)))\n"
    end
  end

  private def self.bind(frame : Frame, name : String, type : Type) : UInt32
    slot = frame.reserve
    frame.bindings[name] = slot
    frame.types[slot] = type
    slot
  end

  private def self.sources(program : Program, owner : Type, storage : Type) : Array(Source)
    value = Var.new("value", storage)
    captured = Var.new("captured", storage)
    field = InstanceVar.new("@entry")
    field.type = storage
    getter = Def.new("entry", body: field)
    getter.owner = owner
    getter.type = storage
    entry = Call.new(Var.new("holder", owner), "entry")
    entry.target_defs = [getter]
    entry.type = storage
    branch = If.new(Var.new("flag", program.bool), value, captured)
    branch.type = storage
    method = Def.new("fresh", body: branch)
    method.owner = program
    method.type = storage
    fresh = Call.new(nil, "fresh")
    fresh.target_defs = [method]
    fresh.type = storage
    yielded = Yield.new
    yielded.type = storage
    relay = Def.new("relay", body: yielded)
    relay.owner = program
    relay.type = storage
    forwarded = Call.new(nil, "relay", block: Block.new(body: value))
    forwarded.target_defs = [relay]
    forwarded.type = storage
    [
      Source.new(value, LOCAL),
      Source.new(captured, CELL),
      Source.new(field, FIELD),
      Source.new(entry, MEMBER, PARENT),
      Source.new(branch, LOCAL | CELL),
      Source.new(fresh, 0_u8),
      Source.new(yielded, ALL),
      Source.new(forwarded, LOCAL),
      Source.new(Primitive.new("opaque", storage), ALL),
    ]
  end

  private def self.events(program : Program, owner : Type) : Array(Event)
    replacement = Var.new("replacement", program.int32)
    write = Assign.new(Var.new("value"), replacement)
    [
      Event.new(Nop.new, 0_u8),
      Event.new(Assign.new(Var.new("other"), replacement), OTHER),
      Event.new(write, LOCAL),
      Event.new(Assign.new(Var.new("captured"), replacement), CELL),
      Event.new(Assign.new(InstanceVar.new("@entry"), replacement), FIELD),
      Event.new(Assign.new(Var.new("holder"), Var.new("other_holder", owner)), PARENT | MEMBER),
      Event.new(If.new(Var.new("flag", program.bool), write), LOCAL),
      Event.new(TypeDeclaration.new(Var.new("value"), Path.new("Int32"), replacement), LOCAL),
      Event.new(Rescue.new(name: "value"), LOCAL),
      Event.new(Call.new(nil, "update"), CELL | FIELD | MEMBER),
      Event.new(Yield.new, ALL),
      Event.new(Primitive.new("opaque"), ALL),
    ]
  end

  # Each route evaluates two operations. A single reachable write matters
  # even if the next operation restores the old value. Passing only a tag
  # to a method that ignores an argument observes no payload.
  def self.each(program : Program, owner : Type, &check : Row -> Nil) : Nil
    storage = owner.lookup_instance_var("@entry").type
    frame = Frame.new(owner, 0_u32)
    bind(frame, "value", storage)
    bind(frame, "holder", owner)
    bind(frame, "self", owner)
    frame.captured_slots[bind(frame, "captured", storage)] = 0_u32
    compiler = Lowering.new(program)
    operations = events(program, owner)
    joins = [
      {storage, storage},
      {program.object, storage},
      {storage, program.object},
      {program.object, program.object},
    ] of {Type, Type}
    sources(program, owner, storage).each do |source|
      operations.each do |first|
        operations.each do |second|
          interval = [first.expression, second.expression]
          writes = first.writes | second.writes
          DelayedRead::Site.values.each do |site|
            joins.each do |intermediate, result|
              {false, true}.each do |observes|
                choice = compiler.read_for_spec(frame, source.expression, interval, storage,
                  site: site, intermediate: intermediate, result: result, observes: observes)
                consumes = observes || site.exit? || site.handler?
                reads = consumes ? source.reads : 0_u8
                exact = storage == intermediate && storage == result
                check.call(Row.new(reads, source.parent, writes, exact, choice))
              end
            end
          end
        end
      end
    end
  end

  # Write a finite relation over observed choices. The first three queries
  # seek counterexamples. The next three require real witnesses. The last
  # two deliberately drop the answer guard to demonstrate reachable faults.
  def self.solver(rows : Set(Row)) : String
    String.build do |io|
      io << "(set-logic QF_BV)\n"
      %w(reads parent writes answer).each do |name|
        io << "(declare-const " << name << " (_ BitVec 8))\n"
      end
      io << "(declare-const exact Bool)\n(assert (or\n"
      rows.each { |row| row.emit(io) }
      io << "))\n"
      io << "(define-fun overlap () Bool (distinct (bvand reads writes) #x00))\n"
      io << "(define-fun detached () Bool (distinct (bvand parent writes) #x00))\n"
      DelayedRead::Choice.values.each do |choice|
        io << "(define-fun " << choice << " () Bool (= answer (_ bv" << choice.value << " 8)))\n"
      end
      {"(and Snapshot overlap)", "(and Home detached)", "(and Home (not exact))",
       "Snapshot", "Home", "Unproven", "overlap", "detached"}.each do |condition|
        io << "(push)\n(assert " << condition << ")\n(check-sat)\n(pop)\n"
      end
    end
  end
end
