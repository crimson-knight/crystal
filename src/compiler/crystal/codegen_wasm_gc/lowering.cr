# crystal: strict

module Crystal::WasmGC
  # Every expression yields one eqref. Nil is ref.null and numbers carry a
  # typed payload. This keeps locals stable through narrowing and loop joins.
  class Lowering
    private EQ       = 0x6d_u8
    private I32      = 0x7f_u8
    private I64      = 0x7e_u8
    private F64      = 0x7c_u8
    private VOID     = 0x40_u8
    private BYTES    =   0_u32
    private BYTE_REF = 0x64_u8

    @builder = ModuleBuilder.new
    @functions = {} of UInt64 => UInt32
    @plan : TypePlanner
    @frame : Frame
    @write : UInt32
    @exit : UInt32
    @exception_tag : UInt32

    def initialize(@program : Program)
      @builder.add_array(0x78)
      @plan = TypePlanner.new(@program, @builder)
      @frame = Frame.new(@program, 0_u32)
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
      field(@program.exception, "@message")
      write_string(2)
      code.i(1).op(0x10).u(@exit)
      code.emit_into(entry)
      @builder.encode
    end

    private def code : Instructions
      @frame.code
    end

    private def enter(opcode : UInt8, result : UInt8 = VOID, label : Symbol = :nested) : Nil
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
      when Nop, NilLiteral, Def, ClassDef, ModuleDef, Annotation, AnnotationDef, Macro, Include, Extend, LibDef, FunDef, Alias, Path, Generic
        code.null
      when NumberLiteral
        number(node)
      when BoolLiteral
        box_header(@program.bool)
        code.i(node.value ? 1 : 0)
        construct(@program.bool)
      when StringLiteral
        string(node.value)
      when Var
        slot = @frame.slot(node.name)
        code.load(slot)
        if cell = @frame.captured_slots[slot]?
          code.cast(cell).gc(2).u(cell).u(1)
        end
      when InstanceVar
        code.load(@frame.slot("self"))
        field(@frame.owner, node.name)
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
          visit(value)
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
          visit(node.truthy? ? node.then : node.else)
        else
          condition(node.cond)
          enter(4, EQ)
          visit(node.then)
          code.op(5)
          visit(node.else)
          leave
        end
      when While
        enter(2, VOID, :done)
        enter(3, VOID, :repeat)
        condition(node.cond)
        code.op(0x45).op(0x0d).u(code.depth(:done))
        visit(node.body)
        code.op(0x1a).op(0x0c).u(code.depth(:repeat))
        leave
        leave
        code.null
      when Break
        if @yielding
          code.null.op(0x0c).u(code.depth(:yield_break))
        else
          code.op(0x0c).u(code.depth(:done))
        end
      when Next
        if @yielding
          code.null.op(0x0c).u(code.depth(:yield_next))
        else
          code.op(0x0c).u(code.depth(:repeat))
        end
      when IsA
        box_header(@program.bool)
        visit(node.obj)
        if node.nil_check? || node.const.type.nil_type?
          code.op(0xd1)
        else
          code.test(@plan.index(node.const.type.instance_type))
        end
        construct(@program.bool)
      when RespondsTo
        box_header(@program.bool)
        code.i(node.obj.type.filter_by_responds_to(node.name) ? 1 : 0)
        construct(@program.bool)
      when ExceptionHandler
        handle(node)
      when PointerOf
        node.raise "wasm32-gc does not support pointerof"
      else
        node.raise "wasm32-gc cannot lower #{node.class}"
      end
    end

    private def box_header(type : Type) : Nil
      code.i(@plan.index(type).to_i32)
    end

    private def construct(type : Type) : Nil
      code.gc(0).u(@plan.index(type))
    end

    private def field(type : Type, identifier : String) : Nil
      index = @plan.index(type)
      code.cast(index).gc(2).u(index).u(@plan.field_index(type, identifier))
    end

    private def assign(node : Assign) : Nil
      target = node.target
      visit(node.value)
      if @plan.copy_value?(node.value.type)
        copy_struct(node.value.type)
      end
      case target
      when Var
        slot = @frame.slot(target.name)
        if cell = @frame.captured_slots[slot]?
          value = @frame.reserve
          code.store(value).load(slot).cast(cell).load(value).gc(5).u(cell).u(1).load(value)
        else
          code.op(0x22).u(slot)
        end
      when InstanceVar
        value = @frame.reserve
        index = @plan.index(@frame.owner)
        code.store(value).load(@frame.slot("self")).cast(index).load(value)
        code.gc(5).u(index).u(@plan.field_index(@frame.owner, target.name)).load(value)
      else
        target.raise "wasm32-gc unsupported assignment to #{target.class}"
      end
    end

    private def copy_struct(type : Type) : Nil
      source = @frame.reserve
      index = @plan.index(type)
      code.store(source)
      box_header(type)
      @plan.field_count(type).times do |position|
        code.load(source).cast(index).gc(2).u(index).u(position.to_u32 + 1_u32)
      end
      construct(type)
    end

    private def condition(node : ASTNode) : Nil
      visit(node)
      if node.type == @program.bool
        field(@program.bool, "@value")
      else
        value = @frame.reserve
        code.store(value).load(value).test(@plan.index(@program.bool))
        enter(4, I32)
        code.load(value)
        field(@program.bool, "@value")
        code.op(5).load(value).op(0xd1).op(0x45)
        leave
      end
    end

    private def invoke(node : Call) : Nil
      targets = node.target_defs
      node.raise "wasm32-gc unresolved call #{node.name}" unless targets && !targets.empty?
      receiver = @frame.reserve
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
        index = @frame.reserve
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
        enter(4, EQ)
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
      primitive = target.body
      if primitive.is_a?(Primitive)
        case primitive.name
        when "allocate"
          box_header(node.type)
          @plan.field_count(node.type).times { code.null }
          construct(node.type)
        when "wasm_gc_puts"
          print_value(target.args.first.type, arguments.first)
          code.null
        when "wasm_gc_raise"
          if node.args.first.type == @program.string
            box_header(@program.exception)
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
             "wasm_gc_buffer_size", "wasm_gc_string_bytes", "wasm_gc_string_new"
          buffer_operation(node, target, primitive.name, receiver, arguments)
        when "convert", "unchecked_convert"
          box_header(node.type)
          code.load(receiver)
          field(target.owner, "@value")
          construct(node.type)
        else
          node.raise "wasm32-gc unsupported primitive #{primitive.name}"
        end
      elsif block = node.block
        inline_block(target, block, receiver, arguments)
      else
        index = function(target)
        code.load(receiver)
        arguments.each { |argument| code.load(argument) }
        code.op(0x10).u(index)
      end
    end

    private def function(target : Def) : UInt32
      if index = @functions[target.object_id]?
        return index
      end
      count = target.args.size.to_u32 + 1_u32
      signature = @builder.add_signature(Array(UInt8).new(count, EQ), [EQ])
      frame = Frame.new(target.owner, count)
      frame.bindings["self"] = 0_u32
      target.args.each_with_index { |arg, index| frame.bindings[arg.name] = index.to_u32 + 1_u32 }
      body = Binary.new
      index = @builder.add_function(target.name, signature, frame.list_of_locals, body)
      @functions[target.object_id] = index
      caller = @frame
      @frame = frame
      prepare_captures(target.vars)
      visit(target.body)
      code.op(0x1a).null if target.type.nil_type?
      code.emit_into(body)
      @frame = caller
      index
    end

    private def string(text : String) : Nil
      box_header(@program.string)
      code.i(0).i(text.bytesize).gc(9).u(BYTES).u(@builder.add_data(text.to_slice))
      construct(@program.string)
    end

    private def write_string(fd : Int32) : Nil
      field(@program.string, "@bytes")
      bytes = @frame.reserve
      size = @frame.reserve(I32)
      code.store(bytes).load(bytes).cast(BYTES).gc(15).store(size)
      code.i(fd).load(bytes).cast(BYTES).i(0).load(size).op(0x10).u(@write)
      code.load(size).op(0x45)
      enter(4, I32)
      code.i(1).op(5).load(bytes).cast(BYTES).load(size).i(1).op(0x6b).gc(13).u(BYTES).i(10).op(0x47)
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
      result = @frame.reserve
      exception = @frame.reserve
      enter(2, VOID, :handled)
      begin_catch
      visit(node.body)
      code.store(result)
      if alternative = node.else
        visit(alternative)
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
            code.load(exception).store(@frame.slot(identifier))
          end
          visit(handler.body)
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
