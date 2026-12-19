# crystal: strict

class Crystal::WasmGC::Lowering
  # Buffer(UInt8) uses a packed mutable array. Other buffers store nullable
  # references and are initialized by the prelude before a logical read.
  private def buffer_operation(node : Call, target : Def, operation : String, receiver : UInt32, arguments : Array(UInt32)) : Nil
    case operation
    when "wasm_gc_string_bytes"
      code.load(receiver)
      field(@program.string, "@bytes")
    when "wasm_gc_string_new"
      box_header(@program.string)
      code.load(arguments.first)
      construct(@program.string)
    when "wasm_gc_buffer_new"
      code.load(arguments.first)
      field(@program.uint32, "@value")
      code.gc(7).u(@plan.index(node.type))
    when "wasm_gc_buffer_size"
      box_header(@program.uint32)
      code.load(receiver).cast(@plan.index(target.owner)).gc(15)
      construct(@program.uint32)
    when "wasm_gc_buffer_get", "wasm_gc_buffer_set"
      index = @plan.index(target.owner)
      reading = operation == "wasm_gc_buffer_get"
      box_header(@program.uint8) if reading && index == BYTES
      code.load(receiver).cast(index).load(arguments.first)
      field(@program.uint32, "@value")
      if reading
        if index == BYTES
          code.gc(13).u(index)
          construct(@program.uint8)
        else
          code.gc(11).u(index)
        end
      else
        code.load(arguments.last)
        field(@program.uint8, "@value") if index == BYTES
        code.gc(14).u(index).load(arguments.last)
      end
    else
      node.raise "wasm32-gc unsupported buffer operation #{operation}"
    end
  end

  # A call with a yield is specialized to its syntactic block. Keeping its
  # caller's bindings distinct lets the block update a captured variable.
  record YieldSite, block : Block, bindings : Hash(String, UInt32), owner : Type
  @yield_sites = [] of YieldSite
  @yielding = false

  private def inline_block(target : Def, block : Block, receiver : UInt32, arguments : Array(UInt32)) : Nil
    site = YieldSite.new(block, @frame.bindings, @frame.owner)
    @yield_sites << site
    @frame.bindings = {"self" => receiver}
    @frame.owner = target.owner
    target.args.each_with_index { |arg, index| @frame.bindings[arg.name] = arguments[index] }
    enter(2, EQ, :yield_break)
    visit(target.body)
    leave
    @frame.bindings = site.bindings
    @frame.owner = site.owner
    @yield_sites.pop
  end

  private def yield_block(node : Yield) : Nil
    site = @yield_sites.last? || node.raise "wasm32-gc yield requires an attached block"
    caller = @frame.bindings
    owner = @frame.owner
    bindings = site.bindings.dup
    node.exps.each_with_index do |expression, index|
      visit(expression)
      if parameter = site.block.args[index]?
        slot = @frame.reserve
        bindings[parameter.name] = slot
        code.store(slot)
      else
        code.op(0x1a)
      end
    end
    @frame.bindings = bindings
    @frame.owner = site.owner
    outer = @yielding
    @yielding = true
    enter(2, EQ, :yield_next)
    visit(site.block.body)
    leave
    @yielding = outer
    @frame.bindings = caller
    @frame.owner = owner
  end

  @proc_signatures = {} of UInt32 => UInt32

  private def proc_signature(arity : UInt32) : UInt32
    @proc_signatures[arity] ||= @builder.add_signature(Array(UInt8).new(arity + 1_u32, EQ), [EQ])
  end

  @cell_type : UInt32?

  # One cell per captured binding, allocated before branching. Sibling Procs
  # and the creating frame must observe the same writes, even on exceptions.
  private def prepare_captures(variables : MetaVars?) : Nil
    return unless variables
    variables.each_value do |variable|
      next unless variable.closured? && variable.type?
      slot = @frame.slot(variable.name)
      next if @frame.captured_slots[slot]?
      cell = @cell_type ||= @builder.add_struct(@plan.root_index, [I32, EQ])
      @frame.captured_slots[slot] = cell
      code.i(cell.to_i32).load(slot).gc(0).u(cell).store(slot)
    end
  end

  # Each environment holds references to the creator's captured cells.
  private def closure(node : ProcLiteral) : Nil
    definition = node.def
    outer = @frame
    names = outer.bindings.keys
    fields = Array(UInt8).new(names.size, EQ)
    environment = @builder.add_struct(@plan.root_index, [I32] + fields)
    arity = definition.args.size.to_u32
    callee = Frame.new(outer.owner, arity + 1_u32)
    definition.args.each_with_index { |arg, index| callee.bindings[arg.name] = index.to_u32 + 1_u32 }
    body = Binary.new
    function_index = @builder.add_function("closure", proc_signature(arity), callee.list_of_locals, body)
    @builder.declare_function(function_index)
    @frame = callee
    names.each_with_index do |identifier, position|
      next if callee.bindings[identifier]?
      slot = callee.slot(identifier)
      if cell = outer.captured_slots[outer.slot(identifier)]?
        callee.captured_slots[slot] = cell
      end
      code.load(0).cast(environment).gc(2).u(environment).u(position.to_u32 + 1_u32).store(slot)
    end
    prepare_captures(definition.vars)
    visit(definition.body)
    code.emit_into(body)
    @frame = outer
    box_header(node.type)
    code.op(0xd2).u(function_index).i(environment.to_i32)
    names.each { |identifier| code.load(outer.slot(identifier)) }
    code.gc(0).u(environment)
    construct(node.type)
  end

  private def call_proc(type : Type, receiver : UInt32, arguments : Array(UInt32)) : Nil
    signature = proc_signature(arguments.size.to_u32)
    code.load(receiver)
    field(type, "@environment")
    arguments.each { |argument| code.load(argument) }
    code.load(receiver)
    field(type, "@function")
    code.cast(signature).op(0x14).u(signature)
  end
end
