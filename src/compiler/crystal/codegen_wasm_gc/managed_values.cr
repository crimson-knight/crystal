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
      element = @plan.buffer_element(target.owner) || node.raise "wasm32-gc does not support a buffer operation on #{target.owner}"
      code.load(receiver).load(arguments.first)
      if operation == "wasm_gc_buffer_get"
        code.gc(@plan.load_opcode(element, 11).to_u32).u(index)
        coerce(element, target.type)
      else
        value = arguments.last
        source = @frame.types[value]
        code.load(value)
        convert_for_storage(source, element)
        code.gc(14).u(index).load(value)
        coerce(source, target.type)
      end
      copy_value(target.type)
    else
      node.raise "wasm32-gc does not support buffer operation #{operation}"
    end
  end

  private def inline_block(node : Call, target : Def, block : Block, receiver : UInt32, arguments : Array(UInt32)) : Nil
    if @frame.list_of_inlined_methods.any?(&.same?(target))
      node.raise "wasm32-gc does not support a method with a block that calls itself (#{node.name})"
    end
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
    site = YieldSite.new(block, @frame.bindings, @frame.owner, @frame.variables, @frame.list_of_inlined_methods)
    @frame.list_of_yield_sites << site
    @frame.list_of_inlined_methods = site.list_of_inlined_methods + [target]
    @frame.bindings = bindings
    @frame.owner = target.owner
    target.args.each_with_index(0_u32) { |arg, index| @frame.bindings[arg.name] = arguments[index] }
    prepare_method(target, inline: true)
    enter(2, @plan.storage(node.type), :yield_break)
    @frame.push_target(node, code, node.type)
    @frame.push_target(target, code, node.type)
    visit_as(target.body, target.type)
    body_type = fallthrough_type(target.body)
    unless body_type.no_return?
      if target.type != node.type && !node.type.nil_type? && body_type == target.type
        transfer(target.body)
      end
      coerce(target.type, node.type)
    end
    @frame.list_of_targets.pop
    @frame.list_of_targets.pop
    leave
    code.op(0) if node.type.no_return?
    @frame.bindings = site.bindings
    @frame.owner = site.owner
    @frame.variables = site.variables
    @frame.list_of_inlined_methods = site.list_of_inlined_methods
    @frame.list_of_yield_sites.pop
  end

  private def yield_block(node : Yield) : Nil
    site = @frame.list_of_yield_sites.last? || node.raise "wasm32-gc does not support yield without an attached block"
    node.raise "wasm32-gc does not support scoped yield" if node.scope
    node.raise "wasm32-gc does not support splat block parameters" if site.block.splat_index
    caller = @frame.bindings
    owner = @frame.owner
    variables = @frame.variables
    list_of_inlined_methods = @frame.list_of_inlined_methods
    bindings = site.bindings.dup
    block_vars = site.block.vars
    block_vars.try &.each_value do |variable|
      bindings.delete(variable.name) if variable.belongs_to?(site.block) && !variable.special_var?
    end
    node.exps.each_with_index(0_u32) do |expression, index|
      if (parameter = site.block.args[index]?) && parameter.name != "_"
        type = parameter.type? || expression.type
        if yield_home?(node, site.block, expression, index.to_u32, type)
          slot = @frame.reserve(@plan.storage(type))
          visit(expression, read: defer_read(slot, type))
        else
          visit(expression)
          slot = @frame.reserve(@plan.storage(type))
        end
        coerce(expression.type, type)
        @frame.types[slot] = type
        bindings[parameter.name] = slot
        code.store(slot)
      else
        visit(expression, discarded: true)
        code.op(0x1a)
      end
    end
    # A later yield argument may still write through an earlier place.
    node.exps.each_with_index(0_u32) do |expression, index|
      next unless parameter = site.block.args[index]?
      next if parameter.name == "_"
      slot = bindings[parameter.name]
      copy = has_struct?(expression.type) && place?(expression)
      next unless copy || live_read?(slot)
      load_current(slot, @frame.types[slot])
      copy_value(@frame.types[slot]) if copy
      code.store(slot)
    end
    @frame.bindings = bindings
    @frame.owner = site.owner
    @frame.list_of_inlined_methods = site.list_of_inlined_methods
    prepare_variables(block_vars, site.block, inline: true)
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
    @frame.list_of_inlined_methods = list_of_inlined_methods
  end

  @proc_signatures = {} of Type => UInt32

  private def proc_signature(type : Type) : UInt32
    raise Unsupported.new("a proc call on #{type}") unless type.is_a?(ProcInstanceType)
    @proc_signatures[type] ||= begin
      params = [EQ] of Storage
      type.arg_types.each { |argument| params << @plan.storage(argument) }
      @builder.add_signature(params, [@plan.storage(type.return_type)] of Storage)
    end
  end

  @proc_adapters = {} of {Type, Type} => UInt32

  # Each proc type has its own signature. Wrap the proc on the stack in one
  # that calls it and converts the result: a discarded result becomes nil.
  private def adapt_proc(source : ProcInstanceType, destination : ProcInstanceType) : Nil
    adapter = proc_adapter(source, destination)
    original = @frame.reserve(@plan.storage(source))
    code.store(original).op(0xd2).u(adapter).load(original)
    construct(destination)
  end

  # Returns the function that takes the original proc as its environment.
  private def proc_adapter(source : ProcInstanceType, destination : ProcInstanceType) : UInt32
    @proc_adapters[{source, destination}] ||= begin
      count = source.arg_types.size.to_u32
      caller = @frame
      @frame = Frame.new(@program, count + 1_u32)
      body = Binary.new
      function_index = @builder.add_function("adapt_proc", proc_signature(destination), @frame.list_of_locals, body)
      @builder.declare_function(function_index)
      original = @frame.reserve(@plan.storage(source))
      code.load(0).cast(@plan.index(source)).store(original)
      signature = proc_signature(source)
      code.load(original)
      field(source, "@environment")
      count.times { |position| code.load(position + 1_u32) }
      code.load(original)
      field(source, "@function")
      code.cast(signature).op(0x14).u(signature)
      if source.return_type.no_return?
        code.op(0)
      else
        coerce(source.return_type, destination.return_type)
      end
      code.emit_into(body)
      @frame = caller
      function_index
    end
  end

  # The method still writes to its receiver. All procs created during this
  # invocation share the struct as it was on entry, including nested fields.
  private def prepare_method(target : Def, *, inline : Bool = false) : Nil
    if target.self_closured? && has_struct?(target.owner)
      receiver = @frame.slot("self")
      snapshot = @frame.reserve(@plan.storage(target.owner))
      code.load(receiver)
      copy_value(target.owner)
      code.store(snapshot)
      @frame.self_copies[receiver] = snapshot
    end
    prepare_variables(target.vars, target, inline: inline)
  end

  # A Wasm local lasts for the entire function. Reentering an inlined scope
  # must recreate its cells and restore its implicit nil assignments.
  private def prepare_variables(variables : MetaVars?, scope : Def | Block | FileModule | Nil = nil, *, inline : Bool = false) : Nil
    @frame.variables = variables
    return unless variables
    variables.each_value do |variable|
      next if scope && !variable.belongs_to?(scope)
      next unless type = variable.type?
      next if type.no_return? || variable.name == "self"
      check_variable(variable, type)
      initial = @frame.bindings[variable.name]?
      unless variable.closured?
        if initial && @frame.types[initial] != type
          slot = @frame.reserve(@plan.storage(type))
          @frame.types[slot] = type
          @frame.bindings[variable.name] = slot
          code.load(initial)
          coerce(@frame.types[initial], type)
          code.store(slot)
        elsif inline && !initial && variable.dependencies.any?(&.same?(@program.nil_var))
          slot = binding(variable.name, type)
          code.null
          coerce(@program.nil, type)
          code.store(slot)
        end
        next
      end

      cell = @builder.add_struct(@plan.root_index, [@plan.storage(type)] of Storage)
      slot = @frame.reserve(HeapRef.new(cell))
      @frame.types[slot] = type
      @frame.bindings[variable.name] = slot
      @frame.captured_slots[slot] = cell
      if initial
        code.load(initial)
        coerce(@frame.types[initial], type)
        code.gc(0).u(cell)
      else
        code.gc(1).u(cell)
      end
      code.store(slot)
    end
  end

  # Reports a variable at one of its assignments, because the scope that
  # prepares it can start on another line.
  private def check_variable(variable : MetaVar, type : Type) : Nil
    return unless variable.closured?
    @plan.storage(type)
  rescue error : Unsupported
    origin = variable.dependencies.find(&.location)
    raise error unless origin
    origin.raise "wasm32-gc does not support #{error.message}"
  end

  private def closure(node : ProcLiteral) : Nil
    definition = node.def
    observe_closure(definition)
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
    callee.list_of_inlined_methods = outer.list_of_inlined_methods
    definition.args.each_with_index(0_u32) do |arg, index|
      slot = index + 1_u32
      callee.bindings[arg.name] = slot
      callee.types[slot] = arg.type
    end
    body = Binary.new
    function_index = @builder.add_function("closure", proc_signature(node.type), callee.list_of_locals, body)
    @builder.declare_function(function_index)
    @frame = callee
    names.each_with_index(0_u32) do |identifier, position|
      next if callee.bindings[identifier]?
      slot = callee.reserve(fields[position])
      callee.bindings[identifier] = slot
      callee.types[slot] = outer.types[outer.slot(identifier)]
      if cell = outer.captured_slots[outer.slot(identifier)]?
        callee.captured_slots[slot] = cell
      end
      code.load(0).cast(environment).gc(2).u(environment).u(position).store(slot)
    end
    prepare_variables(definition.vars, definition)
    function_result(definition.body, node.return_type)
    code.emit_into(body)
    @frame = outer
    code.op(0xd2).u(function_index)
    names.each do |identifier|
      slot = outer.slot(identifier)
      code.load(outer.self_copies[slot]? || slot)
    end
    code.gc(0).u(environment)
    construct(node.type)
  end

  private def call_proc(node : Call, type : Type, receiver : UInt32, arguments : Array(UInt32)) : Nil
    raise Unsupported.new("a proc call on #{type}") unless type.is_a?(ProcInstanceType)
    signature = proc_signature(type)
    code.load(receiver)
    field(type, "@environment")
    arguments.each_with_index(0_u32) do |argument, index|
      code.load(argument)
      copy_value(@frame.types[argument]) if place?(node.args[index])
      convert_for_storage(@frame.types[argument], type.arg_types[index])
    end
    code.load(receiver)
    field(type, "@function")
    code.cast(signature).op(0x14).u(signature)
  end
end
