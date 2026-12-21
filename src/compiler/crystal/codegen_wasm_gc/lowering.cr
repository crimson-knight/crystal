# crystal: strict

module Crystal::WasmGC
  # Expressions leave their semantic representation on the operand stack.
  # Coerce only where a value crosses into a different static type.
  class Lowering
    private EQ       = 0x6d_u8
    private I32      = 0x7f_u8
    private I64      = 0x7e_u8
    private F64      = 0x7c_u8
    private VOID     = 0x40_u8
    private BYTES    =   0_u32
    private BYTE_REF = 0x64_u8

    @builder = ModuleBuilder.new
    @literals = {} of String => UInt32
    @initialize_literals = Instructions.new
    @functions = {} of UInt64 => UInt32
    @plan : TypePlanner
    @frame : Frame
    @write : UInt32
    @exit : UInt32
    @exception_tag : UInt32

    def initialize(@program : Program)
      @builder.add_array(0x78_u8)
      @plan = TypePlanner.new(@program, @builder)
      @frame = Frame.new(@program, 0_u32, @program.nil)
      write_type = @builder.add_signature([I32, BYTE_REF, I32, I32], [] of UInt8)
      exit_type = @builder.add_signature([I32], [] of UInt8)
      @write = @builder.add_import("crystal_host", "write", write_type)
      @exit = @builder.add_import("crystal_host", "exit", exit_type)
      @exception_tag = @builder.add_tag(@builder.add_signature([EQ], [] of UInt8))
    end

    # Exports the host ABI and compiles all reachable method specializations.
    def lower(node : ASTNode) : Bytes
      getter_type = @builder.add_signature([BYTE_REF, I32], [I32])
      getter_body = Binary.new
      Instructions.new.load(0).load(1).gc(13).u(BYTES).emit_into(getter_body)
      getter = @builder.add_function("bytes_get", getter_type, [] of UInt8, getter_body)
      @builder.add_export("bytes_get", getter)
      entry = Binary.new
      signature = @builder.add_signature([] of UInt8, [] of UInt8)
      start = @builder.add_function("_start", signature, @frame.list_of_locals, entry)
      @builder.add_export("_start", start)
      begin_catch
      prepare_captures(@program.vars)
      visit(node)
      code.op(0x1a).op(0x0f)
      end_catch
      code.cast(@plan.index(@program.exception))
      field(@program.exception, "@message")
      write_string(2)
      code.i(1).op(0x10).u(@exit)
      code.emit_into(entry)
      unless @literals.empty?
        initializer = Binary.new
        @initialize_literals.emit_into(initializer)
        @builder.start = @builder.add_function("initialize_literals", signature, [] of UInt8, initializer)
      end
      @builder.encode
    end

    private def code : Instructions
      @frame.code
    end

    private def enter(opcode : UInt8, result : Storage = VOID, label : Symbol = :nested) : Nil
      @frame.code = code.open(opcode, result, label)
    end

    private def leave : Nil
      @frame.code = code.close
    end

    private def visit(node : ASTNode) : Nil
      case node
      when Expressions
        code.null
        node.expressions.each do |expression|
          code.op(0x1a)
          visit(expression)
        end
      when FileNode
        visit(node.node)
      when Nop, NilLiteral, Def, ClassDef, ModuleDef, Annotation, AnnotationDef, Macro, Include, Extend, LibDef, FunDef, Alias, Generic
        code.null
      when Path
        literal = node.target_const.try(&.value)
        literal.is_a?(NumberLiteral) ? number(literal) : code.null
      when Not
        condition(node.exp)
        code.op(0x45)
      when NumberLiteral
        number(node)
      when BoolLiteral
        code.i(node.value ? 1 : 0)
      when CharLiteral
        code.i(node.value.ord)
      when StringLiteral
        string(node.value)
      when Var
        slot = binding(node.name, node.type)
        code.load(slot)
        if cell = @frame.captured_slots[slot]?
          code.gc(2).u(cell).u(0)
        end
        coerce(@frame.types[slot], node.type)
      when InstanceVar
        code.load(@frame.slot("self"))
        field(@frame.owner, node.name)
        coerce(@frame.owner.lookup_instance_var(node.name).type, node.type)
      when Assign
        assign(node)
      when Call
        invoke(node)
      when ProcLiteral
        closure(node)
      when Yield
        yield_block(node)
      when Return
        if value = node.exp
          visit_as(value, @frame.result)
        else
          code.null
        end
        code.op(0x0f)
      when If
        # Cleanup deliberately leaves an impossible arm untyped. Evaluate
        # the condition for side effects and lower only the live branch.
        if node.truthy? || node.falsey?
          visit(node.cond)
          code.op(0x1a)
          visit_as(node.truthy? ? node.then : node.else, node.type)
        else
          condition(node.cond)
          enter(4, @plan.storage(node.type))
          visit_as(node.then, node.type)
          code.op(5)
          visit_as(node.else, node.type)
          leave
        end
      when While
        enter(2, VOID, :done)
        enter(3, VOID, :repeat)
        condition(node.cond)
        code.op(0x45).op(0x0d).u(code.depth(:done))
        outer = @frame.block_results
        @frame.block_results = nil
        visit(node.body)
        @frame.block_results = outer
        code.op(0x1a).op(0x0c).u(code.depth(:repeat))
        leave
        leave
        code.null
      when Break, Next
        if results = @frame.block_results
          if value = node.exp
            visit_as(value, node.is_a?(Break) ? results[0] : results[1])
          else
            code.null
          end
          label = node.is_a?(Break) ? :yield_break : :yield_next
        else
          label = node.is_a?(Break) ? :done : :repeat
        end
        code.op(0x0c).u(code.depth(label))
      when IsA
        visit(node.obj)
        if scalar?(node.obj.type)
          code.op(0x1a).i(node.obj.type.implements?(node.const.type.instance_type) ? 1 : 0)
        elsif node.nil_check? || node.const.type.nil_type?
          code.op(0xd1)
        else
          code.test(@plan.index(node.const.type.instance_type))
        end
      when RespondsTo
        code.i(node.obj.type.filter_by_responds_to(node.name) ? 1 : 0)
      when ExceptionHandler
        handle(node)
      when PointerOf
        node.raise "wasm32-gc does not support pointerof"
      else
        node.raise "wasm32-gc cannot lower #{node.class}"
      end
    end

    private def scalar?(type : Type) : Bool
      type.is_a?(PrimitiveType) && !type.nil_type?
    end

    private def visit_as(node : ASTNode, type : Type) : Nil
      visit(node)
      coerce(node.type, type)
    end

    private def coerce(source : Type, destination : Type) : Nil
      return if source == destination || source.no_return?
      if destination.nil_type?
        code.op(0x1a).null
      elsif source.nil_type?
        code.op(0x1a).op(0xd0).op(0x71) # none is the bottom of the internal heap hierarchy
      elsif scalar?(source)
        construct(source) unless scalar?(destination)
      elsif scalar?(destination)
        code.cast(@plan.index(destination))
        field(destination, "@value")
      elsif (storage = @plan.storage(destination)).is_a?(HeapRef) && storage != @plan.storage(source)
        code.cast(storage.index, destination.nilable?)
      end
    end

    private def binding(identifier : String, fallback : Type) : UInt32
      @frame.bindings[identifier] ||= begin
        type = @frame.variables.try(&.[identifier]?.try(&.type?)) || fallback
        slot = @frame.reserve(@plan.storage(type))
        @frame.types[slot] = type
        slot
      end
    end

    private def construct(type : Type) : Nil
      code.gc(0).u(@plan.index(type))
    end

    private def field(type : Type, identifier : String) : Nil
      index = @plan.index(type)
      payload = type.is_a?(PrimitiveType) ? type : type.lookup_instance_var?(identifier).try(&.type?)
      opcode = payload ? @plan.load_opcode(payload, 2) : 2_u32
      code.gc(opcode).u(index).u(@plan.field_index(type, identifier))
    end

    private def assign(node : Assign) : Nil
      target = node.target
      type = node.value.type
      visit(node.value)
      copy_struct(type) if @plan.copy_value?(type)
      case target
      when Var
        slot = binding(target.name, type)
        stored = @frame.types[slot]
        if cell = @frame.captured_slots[slot]?
          value = @frame.reserve(@plan.storage(type))
          code.store(value).load(slot).load(value)
          coerce(type, stored)
          code.gc(5).u(cell).u(0).load(value)
        elsif stored == type
          code.op(0x22).u(slot)
        else
          value = @frame.reserve(@plan.storage(type))
          code.op(0x22).u(value)
          coerce(type, stored)
          code.store(slot).load(value)
        end
      when InstanceVar
        value = @frame.reserve(@plan.storage(type))
        index = @plan.index(@frame.owner)
        position = @plan.field_index(@frame.owner, target.name)
        @builder.mark_mutable(index, position)
        code.store(value).load(@frame.slot("self")).load(value)
        coerce(type, @frame.owner.lookup_instance_var(target.name).type)
        code.gc(5).u(index).u(position).load(value)
      else
        target.raise "wasm32-gc unsupported assignment to #{target.class}"
      end
      coerce(type, node.type)
    end

    private def copy_struct(type : Type) : Nil
      source = @frame.reserve(@plan.storage(type))
      code.store(source)
      type.all_instance_vars.each_key do |key|
        code.load(source)
        field(type, key)
      end
      construct(type)
    end

    private def condition(node : ASTNode) : Nil
      visit(node)
      type = node.type
      return if type == @program.bool
      if scalar?(type)
        code.op(0x1a).i(1)
      elsif type.is_a?(UnionType) && type.union_types.includes?(@program.bool)
        value = @frame.reserve
        code.store(value).load(value).test(@plan.index(@program.bool))
        enter(4, I32)
        code.load(value).cast(@plan.index(@program.bool))
        field(@program.bool, "@value")
        code.op(5).load(value).op(0xd1).op(0x45)
        leave
      else
        code.op(0xd1).op(0x45)
      end
    end

    private def invoke(node : Call) : Nil
      targets = node.target_defs
      node.raise "wasm32-gc unresolved call #{node.name}" unless targets && !targets.empty?
      receiver_type = node.obj.try(&.type?) || @frame.owner
      receiver = @frame.reserve(@plan.storage(receiver_type))
      @frame.types[receiver] = receiver_type
      if object = node.obj
        visit(object)
      elsif current = @frame.bindings["self"]?
        code.load(current)
      else
        code.null
      end
      code.store(receiver)
      arguments = node.args.map do |argument|
        visit(argument)
        copy_struct(argument.type) if @plan.copy_value?(argument.type)
        index = @frame.reserve(@plan.storage(argument.type))
        @frame.types[index] = argument.type
        code.store(index)
        index
      end
      dispatch(node, targets, 0_u32, receiver, arguments)
    end

    private def dispatch(node : Call, targets : Array(Def), position : UInt32, receiver : UInt32, arguments : Array(UInt32)) : Nil
      target = targets[position]
      if position + 1 < targets.size
        # The semantic pass orders the applicable definitions by specificity.
        code.load(receiver).test(@plan.index(target.owner))
        enter(4, @plan.storage(node.type))
        invoke_target(node, target, receiver, arguments)
        code.op(5)
        dispatch(node, targets, position + 1_u32, receiver, arguments)
        leave
      else
        invoke_target(node, target, receiver, arguments)
      end
    end

    private def invoke_target(node : Call, target : Def, receiver : UInt32, arguments : Array(UInt32)) : Nil
      if target.is_a?(External)
        node.raise "wasm32-gc does not support lib call #{target.name}"
      end
      if target.owner != @frame.types[receiver] && !target.owner.is_a?(Program) && !target.owner.metaclass?
        code.load(receiver)
        coerce(@frame.types[receiver], target.owner)
        receiver = @frame.reserve(@plan.storage(target.owner))
        @frame.types[receiver] = target.owner
        code.store(receiver)
      end
      arguments = arguments.map_with_index do |slot, index|
        type = target.args[index].type
        next slot if type == @frame.types[slot]
        code.load(slot)
        coerce(@frame.types[slot], type)
        converted = @frame.reserve(@plan.storage(type))
        @frame.types[converted] = type
        code.store(converted)
        converted
      end
      primitive = target.body
      if primitive.is_a?(Primitive)
        case primitive.name
        when "allocate"
          code.gc(1).u(@plan.index(node.type))
        when "wasm_gc_puts"
          print_value(target.args.first.type, arguments.first)
          code.null
        when "wasm_gc_raise"
          if target.args.first.type == @program.string
            code.load(arguments.first)
            construct(@program.exception)
          else
            code.load(arguments.first)
          end
          code.op(8).u(@exception_tag)
        when "binary"
          arithmetic(node, target, receiver, arguments.first)
        when "proc_call"
          call_proc(target.owner, receiver, arguments)
        when "wasm_gc_buffer_new", "wasm_gc_buffer_get", "wasm_gc_buffer_set",
             "wasm_gc_buffer_size", "wasm_gc_buffer_copy", "wasm_gc_string_bytes", "wasm_gc_string_new", "wasm_gc_string_size"
          buffer_operation(node, target, primitive.name, receiver, arguments)
        when "convert", "unchecked_convert"
          convert(target.owner, node.type, receiver, primitive.name == "convert")
        else
          node.raise "wasm32-gc unsupported primitive #{primitive.name}"
        end
      elsif direct_constructor?(target, arguments)
        construct(target.type)
      elsif block = node.block
        return inline_block(target, block, receiver, arguments, node.type)
      else
        index = function(target)
        if target.owner.is_a?(Program) || target.owner.metaclass?
          code.null
        else
          code.load(receiver)
        end
        arguments.each { |argument| code.load(argument) }
        code.op(0x10).u(index)
      end
      coerce(target.type, node.type)
    end

    # A generated new whose entire initializer copies parameters to fields
    # can construct the object in one step. Keep arbitrary initializers intact.
    private def direct_constructor?(target : Def, arguments : Array(UInt32)) : Bool
      return false unless target.new? && !arguments.empty?
      body = target.body
      return false unless body.is_a?(Expressions)
      init = body.expressions[1]?
      return false unless init.is_a?(Call) && init.name == "initialize"
      definitions = init.target_defs
      return false unless definitions && definitions.size == 1
      definition = definitions.first
      fields = target.type.all_instance_vars
      assignments = definition.body
      writes = assignments.is_a?(Expressions) ? assignments.expressions : [assignments]
      return false unless writes.size == fields.size && writes.size == arguments.size
      writes.each_with_index do |write, index|
        return false unless write.is_a?(Assign)
        field = write.target
        value = write.value
        return false unless field.is_a?(InstanceVar) && value.is_a?(Var)
        return false unless @plan.field_index(target.type, field.name) == index && value.name == definition.args[index].name
      end
      fields.values.each_with_index do |variable, index|
        slot = arguments[index]
        code.load(slot)
        coerce(@frame.types[slot], variable.type)
      end
      true
    end

    private def function(target : Def) : UInt32
      if index = @functions[target.object_id]?
        return index
      end
      count = target.args.size.to_u32 + 1_u32
      params = [@plan.storage(target.owner)] of Storage
      target.args.each { |arg| params << @plan.storage(arg.type) }
      signature = @builder.add_signature(params, [@plan.storage(target.type)] of Storage)
      frame = Frame.new(target.owner, count, target.type)
      frame.bindings["self"] = 0_u32
      frame.types[0_u32] = target.owner
      target.args.each_with_index do |arg, position|
        slot = position.to_u32 + 1_u32
        frame.bindings[arg.name] = slot
        frame.types[slot] = arg.type
      end
      body = Binary.new
      index = @builder.add_function(target.name, signature, frame.list_of_locals, body)
      @functions[target.object_id] = index
      caller = @frame
      @frame = frame
      prepare_captures(target.vars)
      visit_as(target.body, target.type)
      code.emit_into(body)
      @frame = caller
      index
    end

    # array.init_data needs a function body. Allocate each immutable global
    # in its constant expression and populate the bytes in the start function.
    private def string(text : String) : Nil
      global = @literals[text] ||= begin
        index = @plan.index(@program.string)
        initializer = Binary.new
        Instructions.new.i(text.bytesize).gc(7).u(BYTES).i(text.bytesize).gc(0).u(index).emit_into(initializer)
        slot = @builder.add_global(HeapRef.new(index, false), initializer, mutable: false)
        unless text.empty?
          segment = @builder.add_data(text.to_slice)
          @initialize_literals.op(0x23).u(slot).gc(2).u(index).u(0).i(0).i(0).i(text.bytesize).gc(18).u(BYTES).u(segment)
        end
        slot
      end
      code.op(0x23).u(global)
    end

    private def write_string(fd : Int32) : Nil
      text = @frame.reserve(@plan.storage(@program.string))
      bytes = @frame.reserve(HeapRef.new(BYTES))
      size = @frame.reserve(I32)
      code.store(text).load(text)
      field(@program.string, "@bytesize")
      code.store(size).load(text)
      field(@program.string, "@bytes")
      code.store(bytes).i(fd).load(bytes).op(0xd4).i(0).load(size).op(0x10).u(@write)
      code.load(size).op(0x45)
      enter(4, I32)
      code.i(1).op(5).load(bytes).load(size).i(1).op(0x6b).gc(13).u(BYTES).i(10).op(0x47)
      leave
      enter(4)
      write_byte(fd, 10)
      leave
    end

    private def write_byte(fd : Int32, value : UInt8) : Nil
      code.i(fd).i(value.to_i32).i(1).gc(6).u(BYTES).i(0).i(1).op(0x10).u(@write)
    end

    private def begin_catch : Nil
      enter(2, EQ)
      enter(0x1f)
      code.u(1).op(0).u(@exception_tag).u(0)
    end

    private def end_catch : Nil
      leave
      code.op(0)
      leave
    end

    private def handle(node : ExceptionHandler) : Nil
      result = @frame.reserve(@plan.storage(node.type))
      exception = @frame.reserve
      enter(2, VOID, :handled)
      begin_catch
      visit_as(node.body, node.type)
      code.store(result)
      if alternative = node.else
        visit_as(alternative, node.type)
        code.store(result)
      end
      code.op(0x0c).u(code.depth(:handled))
      end_catch
      code.store(exception)
      if rescues = node.rescues
        rescues.each do |handler|
          code.i(0)
          if types = handler.types
            types.each do |type|
              code.load(exception).test(@plan.index(type.type.instance_type)).op(0x72)
            end
          else
            code.op(0x1a).i(1)
          end
          enter(4)
          if identifier = handler.name
            slot = binding(identifier, @program.exception)
            code.load(exception)
            coerce(@program.object, @frame.types[slot])
            code.store(slot)
          end
          visit_as(handler.body, node.type)
          code.store(result).op(0x0c).u(code.depth(:handled))
          leave
        end
      end
      cleanup(node)
      code.load(exception).op(8).u(@exception_tag)
      leave
      cleanup(node)
      code.load(result)
    end

    private def cleanup(node : ExceptionHandler) : Nil
      if cleanup = node.ensure
        visit(cleanup)
        code.op(0x1a)
      end
    end
  end
end
