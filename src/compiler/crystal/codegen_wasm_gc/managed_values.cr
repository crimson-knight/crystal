# crystal: strict

class Crystal::WasmGC::Lowering
  private def buffer_operation(node : Call, target : Def, operation : String, receiver : UInt32, arguments : Array(UInt32)) : Nil
    case operation
    when "wasm_gc_string_bytes"
      code.load(receiver)
      field(@program.string, "@bytes")
    when "wasm_gc_string_size"
      code.load(receiver)
      field(@program.string, "@bytesize")
    when "wasm_gc_string_new"
      code.load(arguments.first).op(0xd4).load(arguments.last)
      construct(@program.string)
    when "wasm_gc_buffer_new"
      code.load(arguments.first).gc(7).u(@plan.index(node.type))
    when "wasm_gc_buffer_copy"
      index = @plan.index(target.owner)
      code.load(receiver).load(arguments[1]).load(arguments.first).i(0).load(arguments.last)
      code.gc(17).u(index).u(index).null
    when "wasm_gc_buffer_size"
      code.load(receiver).gc(15)
    when "wasm_gc_buffer_get", "wasm_gc_buffer_set"
      index = @plan.index(target.owner)
      code.load(receiver).load(arguments.first)
      if operation == "wasm_gc_buffer_get"
        code.gc(@plan.load_opcode(target.type, 11)).u(index)
      else
        code.load(arguments.last).gc(14).u(index).load(arguments.last)
      end
    else
      node.raise "wasm32-gc does not support buffer operation #{operation}"
    end
  end

  private def inline_block(node : Call, target : Def, block : Block, receiver : UInt32, arguments : Array(UInt32)) : Nil
    bindings = {"self" => receiver}
    if target.uses_block_arg? && (literal = block.fun_literal)
      # Build the closure in the caller's lexical environment. The semantic
      # pass has rewritten any yield in the callee as a call on this binding.
      parameter = target.block_arg || node.raise "wasm32-gc does not support an unnamed captured block"
      visit(literal)
      slot = @frame.reserve(@plan.storage(literal.type))
      @frame.types[slot] = literal.type
      code.store(slot)
      bindings[parameter.name] = slot
    end
    site = YieldSite.new(block, @frame.bindings, @frame.owner, @frame.variables)
    @frame.list_of_yield_sites << site
    @frame.bindings = bindings
    @frame.owner = target.owner
    target.args.each_with_index { |arg, index| @frame.bindings[arg.name] = arguments[index] }
    prepare_captures(target.vars)
    enter(2, @plan.storage(node.type), :yield_break)
    @frame.push_target(node, code, node.type)
    @frame.push_target(target, code, node.type)
    visit_as(target.body, target.type)
    coerce(target.type, node.type)
    @frame.list_of_targets.pop
    @frame.list_of_targets.pop
    leave
    code.op(0) if node.type.no_return?
    @frame.bindings = site.bindings
    @frame.owner = site.owner
    @frame.variables = site.variables
    @frame.list_of_yield_sites.pop
  end

  private def yield_block(node : Yield) : Nil
    site = @frame.list_of_yield_sites.last? || node.raise "wasm32-gc does not support yield without an attached block"
    node.raise "wasm32-gc does not support scoped yield" if node.scope
    node.raise "wasm32-gc does not support splat block parameters" if site.block.splat_index
    caller = @frame.bindings
    owner = @frame.owner
    variables = @frame.variables
    bindings = site.bindings.dup
    node.exps.each_with_index do |expression, index|
      if (parameter = site.block.args[index]?) && parameter.name != "_"
        type = parameter.type? || expression.type
        visit_as(expression, type)
        slot = @frame.reserve(@plan.storage(type))
        @frame.types[slot] = type
        bindings[parameter.name] = slot
        code.store(slot)
      else
        visit(expression)
        code.op(0x1a)
      end
    end
    @frame.bindings = bindings
    @frame.owner = site.owner
    @frame.variables = site.variables
    # A yield inside the block refers to the block of its lexical caller.
    @frame.list_of_yield_sites.pop
    enter(2, @plan.storage(node.type), :yield_next)
    @frame.push_target(site.block, code, node.type)
    visit_as(site.block.body, node.type)
    @frame.list_of_targets.pop
    leave
    code.op(0) if node.type.no_return?
    @frame.list_of_yield_sites << site
    @frame.bindings = caller
    @frame.owner = owner
    @frame.variables = variables
  end

  @proc_signatures = {} of Type => UInt32

  private def proc_signature(type : Type) : UInt32
    raise CompilerError.new("wasm32-gc: invalid closure #{type}") unless type.is_a?(ProcInstanceType)
    @proc_signatures[type] ||= begin
      params = [EQ] of Storage
      type.arg_types.each { |argument| params << @plan.storage(argument) }
      @builder.add_signature(params, [@plan.storage(type.return_type)] of Storage)
    end
  end

  # Allocate one typed cell per captured binding before branching. Sibling
  # closures must see the same updates without boxing each assignment.
  private def prepare_captures(variables : MetaVars?) : Nil
    @frame.variables = variables
    return unless variables
    variables.each_value do |variable|
      next unless variable.closured? && variable.type?
      initial = @frame.bindings[variable.name]?
      next if initial && @frame.captured_slots[initial]?
      cell = @builder.add_struct(@plan.root_index, [@plan.storage(variable.type)] of Storage)
      slot = @frame.reserve(HeapRef.new(cell))
      @frame.types[slot] = variable.type
      @frame.bindings[variable.name] = slot
      @frame.captured_slots[slot] = cell
      if initial
        code.load(initial).gc(0).u(cell)
      else
        code.gc(1).u(cell)
      end
      code.store(slot)
    end
  end

  private def closure(node : ProcLiteral) : Nil
    definition = node.def
    outer = @frame
    names = outer.bindings.keys
    fields = names.map do |identifier|
      slot = outer.slot(identifier)
      if cell = outer.captured_slots[slot]?
        HeapRef.new(cell)
      else
        @plan.storage(outer.types[slot])
      end
    end
    environment = @builder.add_struct(@plan.root_index, fields, mutable: false)
    callee = Frame.new(outer.owner, definition.args.size.to_u32 + 1_u32)
    callee.push_target(definition, nil, node.return_type)
    definition.args.each_with_index do |arg, index|
      slot = index.to_u32 + 1_u32
      callee.bindings[arg.name] = slot
      callee.types[slot] = arg.type
    end
    body = Binary.new
    function_index = @builder.add_function("closure", proc_signature(node.type), callee.list_of_locals, body)
    @builder.declare_function(function_index)
    @frame = callee
    names.each_with_index do |identifier, position|
      next if callee.bindings[identifier]?
      slot = callee.reserve(fields[position])
      callee.bindings[identifier] = slot
      callee.types[slot] = outer.types[outer.slot(identifier)]
      if cell = outer.captured_slots[outer.slot(identifier)]?
        callee.captured_slots[slot] = cell
      end
      code.load(0).cast(environment).gc(2).u(environment).u(position.to_u32).store(slot)
    end
    prepare_captures(definition.vars)
    visit_as(definition.body, node.return_type)
    code.emit_into(body)
    @frame = outer
    code.op(0xd2).u(function_index)
    names.each { |identifier| code.load(outer.slot(identifier)) }
    code.gc(0).u(environment)
    construct(node.type)
  end

  private def call_proc(type : Type, receiver : UInt32, arguments : Array(UInt32)) : Nil
    signature = proc_signature(type)
    code.load(receiver)
    field(type, "@environment")
    arguments.each { |argument| code.load(argument) }
    code.load(receiver)
    field(type, "@function")
    code.cast(signature).op(0x14).u(signature)
  end
end
