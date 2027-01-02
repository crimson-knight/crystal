# crystal: strict

# Translates typed Crystal expressions to WebAssembly GC.
module Crystal::WasmGC
  # Lowers each expression to its semantic stack representation and
  # converts values where they cross a static type boundary.
  #
  # Dispatch tests the stored signature of a proc in a union. A result
  # adapter belongs to the selected definition's argument conversion.
  class Lowering
    private EQ       = 0x6d_u8
    private I32      = 0x7f_u8
    private I64      = 0x7e_u8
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

    # Registers the host imports, byte array and exception tag for *program*.
    def initialize(@program : Program)
      @builder.add_array(0x78_u8)
      @plan = TypePlanner.new(@program, @builder)
      @frame = Frame.new(@program, 0_u32)
      write_type = @builder.add_signature([I32, BYTE_REF, I32, I32] of Storage, [] of Storage)
      exit_type = @builder.add_signature([I32] of Storage, [] of Storage)
      @write = @builder.add_import("crystal_host", "write", write_type)
      @exit = @builder.add_import("crystal_host", "exit", exit_type)
      @exception_tag = @builder.add_tag(@builder.add_signature([EQ] of Storage, [] of Storage))
    end

    # Returns the encoded module bytes for *node* and its reachable methods.
    # Raises `TypeException` for unsupported source constructs or `CompilerError`
    # for missing bindings or invalid layouts.
    def lower(node : ASTNode) : Bytes
      getter_type = @builder.add_signature([BYTE_REF, I32] of Storage, [I32] of Storage)
      getter_body = Binary.new
      Instructions.new.load(0).load(1).gc(13).u(BYTES).emit_into(getter_body)
      getter = @builder.add_function("bytes_get", getter_type, [] of Storage, getter_body)
      @builder.add_export("bytes_get", getter)
      entry = Binary.new
      signature = @builder.add_signature([] of Storage, [] of Storage)
      start = @builder.add_function("_start", signature, @frame.list_of_locals, entry)
      @builder.add_export("_start", start)
      begin_catch
      prepare_variables(@program.vars)
      visit(node, discarded: true)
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
        @builder.start = @builder.add_function("initialize_literals", signature, [] of Storage, initializer)
      end
      emit_proc_reads
      check_unused_positions
      @builder.encode
    rescue error : Unsupported
      node.raise "wasm32-gc does not support #{error.message}"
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

    # A struct expression leaves a place. Only a transfer needs a copy:
    # a receiver selected now must still see writes during arguments or ensure.
    # A discarded assignment can give a fresh RHS to its destination outright.
    private def visit(node : ASTNode, *, discarded : Bool = false, read : DeferredRead? = nil) : Nil
      case node
      when Expressions
        code.null
        node.expressions.each_with_index(0_u32) do |expression, index|
          code.op(0x1a)
          last = index + 1_u32 == node.expressions.size
          visit(expression, discarded: discarded || !last, read: last ? read : nil)
        end
      when FileNode
        visit_file(node)
      when VisibilityModifier
        visit(node.exp, discarded: discarded, read: read)
      when Nop, NilLiteral, Annotation, AnnotationDef, Macro, LibDef, FunDef, Alias
        code.null
      when Generic
        class_value(node)
      when Def, ClassDef, ModuleDef, Include, Extend
        check_declaration(node)
        code.null
      when Path
        if constant = node.target_const
          literal = constant.value
          node.raise "wasm32-gc does not support nonliteral constants" unless literal.simple_literal?
          visit_as(literal, node.type)
        elsif replacement = node.syntax_replacement
          visit(replacement, discarded: discarded)
        else
          class_value(node)
        end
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
        remember_home(read, slot, @frame.types[slot]) if read
        code.load(slot)
        if cell = @frame.captured_slots[slot]?
          code.gc(2).u(cell).u(0)
        end
        coerce(@frame.types[slot], node.type)
      when InstanceVar
        remember_field(read, @frame.slot("self"), @frame.owner, node.name) if read
        code.load(@frame.slot("self"))
        field(@frame.owner, node.name)
        coerce(@frame.owner.lookup_instance_var(node.name).type, node.type)
      when Assign
        if node.discarded? || node.target.is_a?(Path)
          code.null # Literal constants are materialized at each read.
        else
          assign(node.target, node.value, node.type, discarded)
        end
      when TypeDeclaration
        variable = node.var
        if node.discarded?
          code.null
        elsif !variable.is_a?(Var)
          node.raise "wasm32-gc does not support #{variable.class} declarations"
        elsif value = node.value
          assign(variable, value, node.type, discarded)
        else
          # Its first assignment can occur inside a block with cloned bindings.
          if (declared = variable.type?) && !declared.no_return?
            binding(variable.name, declared)
          end
          code.null
        end
      when Call
        invoke(node, read)
      when ProcLiteral
        closure(node)
      when Yield
        yield_block(node)
      when Return, Break, Next
        emit_exit(node, @frame.exit_target(node, node.target))
      when If
        # Cleanup deliberately leaves an impossible arm untyped. Evaluate
        # the condition for side effects and lower only the live branch.
        result_type = fallthrough_type(node)
        if node.truthy? || node.falsey?
          visit(node.cond, discarded: true)
          code.op(0x1a)
          visit_as(node.truthy? ? node.then : node.else, result_type, discarded: discarded, read: read)
        else
          condition(node.cond)
          enter(4, @plan.storage(result_type))
          visit_as(node.then, result_type, discarded: discarded, read: read)
          code.op(5)
          visit_as(node.else, result_type, discarded: discarded, read: read)
          leave
        end
        code.op(0) if result_type.no_return?
      when While
        emit_while(node)
      when IsA, RespondsTo
        visit(node.obj)
        source = node.obj.type
        filtered = node.is_a?(IsA) ? source.filter_by(node.const.type) : source.filter_by_responds_to(node.name)
        if filtered
          slot = @frame.reserve(@plan.storage(source))
          code.store(slot)
          test_type(slot, source, filtered)
        else
          code.op(0x1a).i(0)
        end
      when ExceptionHandler
        handle(node)
      when Unreachable
        code.op(0)
      when PointerOf
        node.raise "wasm32-gc does not support pointerof"
      else
        node.raise "wasm32-gc does not support #{node.class}"
      end
    rescue error : Unsupported
      # Generated nodes have no position. An enclosing expression has one.
      raise error unless node.location
      node.raise "wasm32-gc does not support #{error.message}"
    end

    # A require shares the instruction stream with its caller. The file
    # owns its names, inferred types and closure cells, just as in the
    # semantic visitor. New slots stay distinct even after a nested file.
    private def visit_file(node : FileNode) : Nil
      bindings = @frame.bindings
      variables = @frame.variables
      begin
        file = @program.file_module(node.filename)
        @frame.bindings = {} of String => UInt32
        prepare_variables(file.vars?, file)
        # FileNode has type Nil regardless of its last statement.
        visit_as(node.node, @program.nil, discarded: true)
      ensure
        @frame.bindings = bindings
        @frame.variables = variables
      end
    end

    # The type of a class name says which class it is, so the value itself is
    # an unused null. The planner refuses a type that leaves the class open.
    private def class_value(node : ASTNode) : Nil
      type = node.type?
      raise Unsupported.new("#{node} as a value") unless type && type.metaclass?
      @plan.storage(type)
      code.null
    end

    # Keep declaration-only files instruction-free. Executable class bodies
    # require a separate metaclass context and cannot be silently dropped.
    private def check_declaration(node : ASTNode) : Nil
      if node.is_a?(Def) || node.is_a?(ClassDef) || node.is_a?(Include) || node.is_a?(Extend)
        if hooks = node.hook_expansions
          hooks.each { |hook| check_declaration(hook) }
        end
      end
      case node
      when Expressions
        node.expressions.each { |expression| check_declaration(expression) }
      when FileNode
        check_declaration(node.node)
      when VisibilityModifier
        check_declaration(node.exp)
      when ClassDef, ModuleDef
        check_declaration(node.body)
      when Nop, NilLiteral, Def, Annotation, AnnotationDef, Macro, Include, Extend, LibDef, FunDef, Alias
        return
      when TypeDeclaration
        return unless node.value
        node.raise "wasm32-gc does not support field initializers in type bodies"
      when Assign
        return if node.target.is_a?(Path) || node.discarded?
        node.raise "wasm32-gc does not support assignments in type bodies"
      else
        node.raise "wasm32-gc does not support executable type bodies (#{node.class})"
      end
    end

    # User-visible tests retain the diagnostic for ambiguous proc tests.
    # Overloads instead test exact signatures before performing a conversion.
    private def check_predicate(source : Type, type : Type) : Nil
      return if source == type
      if type.is_a?(UnionType)
        type.union_types.each { |member| check_predicate(source, member) }
      elsif type.module? || type.metaclass? ||
            (type.is_a?(ProcInstanceType) && proc_types(source).any? { |member| member != type && member.implements?(type) })
        raise Unsupported.new("runtime type tests for #{type}")
      end
    end

    private def test_layouts(slot : UInt32, layouts : Array(Type)) : Nil
      layouts.each_with_index(0_u32) do |layout, index|
        code.load(slot)
        layout.nil_type? ? code.op(0xd1) : code.test(@plan.index(layout))
        code.op(0x72) unless index == 0_u32
      end
    end

    private def test_type(slot : UInt32, source : Type, target : Type) : Nil
      check_predicate(source, target)
      decision = @plan.match(source, target)
      if decision.is_a?(TypePlanner::ConstantMatch)
        code.i(decision.always? ? 1 : 0)
      else
        test_layouts(slot, decision)
      end
    end

    private def emit_while(node : While) : Nil
      result_type = fallthrough_type(node)
      result = result_type unless result_type.nil_type? || result_type.no_return?
      enter(2, result ? @plan.storage(result) : VOID, :done)
      done = code
      enter(3, VOID, :repeat)
      if result
        # An endless loop gets its type solely from break values.
        unless node.cond.single_expression.true_literal?
          condition(node.cond)
          code.op(0x45)
          enter(4)
          code.null
          coerce(@program.nil, result)
          code.op(0x0c).u(code.depth(done))
          leave
        end
      else
        condition(node.cond)
        code.op(0x45).op(0x0d).u(code.depth(done))
      end
      @frame.push_target(node, done, result)
      @frame.push_target(node, code, nil, repeat: true)
      visit(node.body, discarded: true)
      @frame.list_of_targets.pop
      @frame.list_of_targets.pop
      code.op(0x1a).op(0x0c).u(code.depth(:repeat))
      leave
      code.op(0) if result
      leave
      code.op(0) if result_type.no_return?
      code.null if result_type.nil_type?
    end

    private def emit_exit(node : ControlExpression, target : ExitTarget) : Nil
      value = node.exp
      copy_result = false
      if result = target.result
        method = target.node
        intermediate = target.branch && method.is_a?(Def) ? method.type : result
        if @frame.list_of_cleanups.size > target.cleanup_depth
          slot = @frame.reserve(@plan.storage(result))
          read = defer_read(slot, result) if value && exit_home?(value, target, intermediate, result)
        end
        if value
          visit(value, discarded: result.nil_type?, read: read)
        else
          code.null
        end
        # Coercion changes the Wasm representation, preserving the place.
        # Defer the transfer for a function return or a wider join until
        # every crossed ensure has had a chance to write into that home.
        source = value ? value.type : @program.nil
        if value && !intermediate.nil_type? && !result.nil_type? && has_struct?(source)
          copy_result = place?(value) && (target.branch.nil? || source != intermediate || intermediate != result)
        end
        coerce(source, intermediate)
        coerce(intermediate, result)
        code.store(slot) if slot
      elsif value
        visit(value, discarded: true)
        code.op(0x1a)
      end
      resume_exit(PendingExit.new(target, slot, copy_result))
    end

    # Register the continuation only with the innermost crossed handler.
    # Dispatch after its ensure can forward the same saved value one level up.
    private def resume_exit(pending : PendingExit) : Nil
      target = pending.target
      if @frame.list_of_cleanups.size > target.cleanup_depth
        cleanup = @frame.list_of_cleanups.last
        cleanup.list_of_exits << pending
        code.i(cleanup.list_of_exits.size).op(0x0c).u(code.depth(cleanup.branch))
      else
        if result = target.result
          if slot = pending.slot
            load_current(slot, result)
          end
          copy_value(result) if pending.copy_result
        end
        if branch = target.branch
          code.op(0x0c).u(code.depth(branch))
        else
          code.op(0x0f)
        end
      end
    end

    private def scalar?(type : Type) : Bool
      type.is_a?(PrimitiveType) && !type.nil_type?
    end

    # A type test can exclude the argument used at the end of a sequence.
    # As in codegen_return and Phi#add, an absent result has no fallthrough.
    # A typed Nil still contributes a value.
    private def fallthrough_type(node : ASTNode) : Type
      node.type? || @program.no_return
    end

    private def visit_as(node : ASTNode, type : Type, *, discarded : Bool = false, read : DeferredRead? = nil) : Nil
      source = fallthrough_type(node)
      visit(node, discarded: discarded || type.nil_type?, read: source == type ? read : nil)
      finish_result(node, source, type, copy: !discarded && source != type)
    end

    # Only an ordinary function returns an independent value. A generated
    # constructor already owns its allocation, and native getters return places.
    private def function_result(body : ASTNode, type : Type, *, returns_place : Bool = false) : Nil
      visit(body, discarded: type.nil_type?)
      finish_result(body, fallthrough_type(body), type, copy: !returns_place)
    end

    private def finish_result(body : ASTNode, source : Type, destination : Type, *, copy : Bool) : Nil
      if source.no_return?
        # Typed exits already terminate the instruction stream. Mark an
        # untyped end only after emitting all effects and earlier exits.
        code.op(0) unless body.type?
      else
        transfer(body) if copy && !destination.nil_type?
        coerce(source, destination)
      end
    end

    private def transfer(node : ASTNode) : Nil
      copy_value(node.type) if place?(node)
    end

    private def place?(node : ASTNode) : Bool
      case node
      when Expressions
        return false unless last = node.expressions.last?
        place?(last)
      when Assign
        place?(node.value)
      when TypeDeclaration
        return false unless value = node.value
        place?(value)
      when Call
        return true if node.block
        return false unless targets = node.target_defs
        targets.any? { |target| target.type == node.type && inline_place?(target) }
      when If
        type = fallthrough_type(node)
        (!node.falsey? && fallthrough_type(node.then) == type && place?(node.then)) ||
          (!node.truthy? && fallthrough_type(node.else) == type && place?(node.else))
      else
        true
      end
    end

    private def inline_place?(target : Def) : Bool
      body = target.body
      (body.is_a?(InstanceVar) || body.is_a?(Var)) && CodeGenVisitor.inlines_body_at_call?(target, body) && fallthrough_type(body) == target.type
    end

    # Converts the value on the stack between two static types. The branches
    # name every pair that has a conversion. All other pairs are an error,
    # because the value would keep the wrong representation.
    private def coerce(source : Type, destination : Type) : Nil
      source = source.remove_alias.remove_typedef
      destination = destination.remove_alias.remove_typedef
      return if source == destination || source.no_return?
      if destination.no_return?
        code.op(0)
      elsif destination.nil_type?
        code.op(0x1a).null
      elsif scalar?(source) && scalar?(destination)
        cast_number(source, destination)
      elsif source.is_a?(ProcInstanceType) && (target = adapted_proc_type(source, destination))
        adapt_proc(source, target)
        coerce(target, destination)
      elsif !convertible?(source, destination)
        @plan.storage(destination) # Names a class value that varies.
        raise Unsupported.new("using #{source} as #{destination}")
      elsif source.nil_type?
        code.op(0x1a).op(0xd0).op(0x71) # none is the bottom of the internal heap hierarchy
      elsif scalar?(source)
        construct(source)
      elsif scalar?(destination)
        code.cast(@plan.index(destination))
        field(destination, "@value")
      elsif source.is_a?(MixedUnionType) && destination.is_a?(ProcInstanceType)
        narrow_proc(source, destination)
      elsif !(list_of_procs = proc_types(source).select { |type| adapted_proc_type(type, destination) }).empty?
        adapt_members(source, destination, list_of_procs)
      elsif (storage = @plan.storage(destination)).is_a?(HeapRef) && storage != @plan.storage(source)
        code.cast(storage.index, destination.nilable?)
      end
    end

    # Wraps the value on the stack if it is one of *list_of_procs*. Every other
    # member of *source* fits *destination* as it is.
    private def adapt_members(source : Type, destination : Type, list_of_procs : Array(ProcInstanceType)) : Nil
      result = @plan.storage(destination)
      value = @frame.reserve(@plan.storage(source))
      code.store(value)
      list_of_procs.each do |type|
        index = @plan.index(type)
        code.load(value).test(index)
        enter(4, result)
        code.load(value).cast(index)
        coerce(type, destination)
        code.op(5)
      end
      code.load(value)
      code.cast(result.index, destination.nilable?) if result.is_a?(HeapRef)
      list_of_procs.each { leave }
    end

    # A heap value keeps its concrete type, so one side must contain the other.
    # A proc type differs in its function signature, so each one needs an equal
    # type or a wrapper on the other side.
    private def convertible?(source : Type, destination : Type) : Bool
      return false if source.metaclass? || destination.metaclass?
      return false unless source.implements?(destination) || destination.implements?(source)
      available = proc_types(source)
      expected = proc_types(destination)
      available.empty? || expected.empty? ||
        available.all? { |type| expected.includes?(type) || adapted_proc_type(type, destination) } ||
        expected.all? { |type| available.includes?(type) }
    end

    private def proc_types(type : Type) : Array(ProcInstanceType)
      @plan.runtime_members(type).select(ProcInstanceType)
    end

    # Returns the proc type that *source* must be wrapped as to fit into
    # *destination*, or nil if it needs no wrapper or has none.
    private def adapted_proc_type(source : ProcInstanceType, destination : Type) : ProcInstanceType?
      expected = proc_types(destination)
      return if expected.includes?(source)
      expected.find { |type| source.implements?(type) }
    end

    # The frontend lets a number fit a wider parameter type and has already
    # checked that a literal fits.
    private def cast_number(source : Type, destination : Type) : Nil
      unless source.is_a?(IntegerType | FloatType) && destination.is_a?(IntegerType | FloatType)
        raise Unsupported.new("using #{source} as #{destination}")
      end
      number = @frame.reserve(@plan.storage(source))
      code.store(number)
      convert(source, destination, number, checked: false)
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
      index = @plan.index(type)
      if payload = @plan.payload_index(type)
        code.gc(0).u(payload)
      end
      code.gc(0).u(index)
    end

    private def default_instance(type : Type) : Nil
      index = @plan.index(type)
      if payload = @plan.payload_index(type)
        code.gc(1).u(payload).gc(0).u(index)
      else
        code.gc(1).u(index)
      end
    end

    private def field_home(type : Type, owner : UInt32) : {UInt32, UInt32}
      index = @plan.index(type)
      if payload = @plan.payload_index(type)
        slot = @frame.reserve(HeapRef.new(payload))
        code.load(owner).gc(2).u(index).u(0).store(slot)
        return {slot, payload}
      end
      {owner, index}
    end

    private def field(type : Type, identifier : String) : Nil
      index = @plan.index(type)
      if layout = @plan.payload_index(type)
        code.gc(2).u(index).u(0)
        index = layout
      end
      payload = type.is_a?(PrimitiveType) ? type : type.lookup_instance_var?(identifier).try(&.type?)
      opcode = payload ? @plan.load_opcode(payload, 2) : 2_u8
      code.gc(opcode.to_u32).u(index).u(@plan.field_index(type, identifier))
    end

    private def assign(target : ASTNode, expression : ASTNode, result : Type, discarded : Bool) : Nil
      type = expression.type
      visit(expression)
      return if target.is_a?(Underscore)
      move = discarded && !place?(expression)
      case target
      when Var
        slot = binding(target.name, type)
        stored = @frame.types[slot]
        if cell = @frame.captured_slots[slot]?
          assign_field(slot, cell, 0_u32, type, stored, move)
        elsif stored == type && !has_struct?(type)
          code.op(0x22).u(slot)
        else
          value = @frame.reserve(@plan.storage(type))
          code.op(0x22).u(value)
          write_value(type) { code.load(slot).i(move ? 1 : 0) }
          coerce(type, stored)
          code.store(slot).load(value)
        end
      when InstanceVar
        owner, index = field_home(@frame.owner, @frame.slot("self"))
        position = @plan.field_index(@frame.owner, target.name)
        @builder.mark_mutable(index, position)
        stored = @frame.owner.lookup_instance_var(target.name).type
        assign_field(owner, index, position, type, stored, move)
      else
        target.raise "wasm32-gc does not support assignment to #{target.class}"
      end
      # Assignment evaluates to the RHS place, independently of the store.
      coerce(type, result)
    end

    private def assign_field(owner : UInt32, index : UInt32, position : UInt32, type : Type, stored : Type, move : Bool) : Nil
      value = @frame.reserve(@plan.storage(type))
      code.store(value).load(owner).load(value)
      write_value(type) { code.load(owner).gc(2).u(index).u(position).i(move ? 1 : 0) }
      coerce(type, stored)
      code.gc(5).u(index).u(position).load(value)
    end

    private def struct_members(type : Type) : Array(Type)?
      type = type.remove_alias.remove_typedef
      return unless type.is_a?(UnionType | GenericClassType) || (type.is_a?(VirtualType) && type.struct?) || type.module?
      @plan.runtime_members(type).select { |member| @plan.copy_value?(member) }
    end

    private def has_struct?(type : Type) : Bool
      if members = struct_members(type)
        !members.empty?
      else
        @plan.copy_value?(type)
      end
    end

    # Test concrete layouts while keeping the original storage type for the
    # join. References, boxed scalars and nil pass through unchanged.
    private def each_struct(type : Type, &block : Type -> Nil) : Nil
      type = type.remove_alias.remove_typedef
      if members = struct_members(type)
        return if members.empty?
        source = @frame.reserve(@plan.storage(type))
        code.store(source)
        members.each do |member|
          index = @plan.index(member)
          code.load(source).test(index)
          enter(4)
          code.load(source).cast(index)
          block.call(member)
          code.store(source)
          leave
        end
        code.load(source)
      elsif @plan.copy_value?(type)
        block.call(type)
      end
    end

    private def copy_value(type : Type) : Nil
      each_struct(type) do |member|
        source = @frame.reserve(@plan.storage(member))
        code.store(source)
        member.all_instance_vars.each do |key, variable|
          code.load(source)
          field(member, key)
          copy_value(variable.type)
        end
        construct(member)
      end
    end

    private def write_value(type : Type, &load_home_and_move_flag : -> Instructions) : Nil
      each_struct(type) do |member|
        load_home_and_move_flag.call
        code.op(0x10).u(struct_writer(member))
      end
    end

    @struct_writers = {} of Type => UInt32

    # (source, old home, can move) -> home. An empty slot or a change of
    # union member can adopt an unobserved fresh object. Otherwise overwrite
    # the existing home recursively so even a pending field receiver survives.
    private def struct_writer(type : Type) : UInt32
      if index = @struct_writers[type]?
        return index
      end
      layout = @plan.index(type)
      storage = @plan.storage(type)
      signature = @builder.add_signature([storage, EQ, I32] of Storage, [storage] of Storage)
      body = Binary.new
      caller = @frame
      @frame = Frame.new(type, 3_u32)
      index = @builder.add_function("store_#{type}", signature, @frame.list_of_locals, body)
      @struct_writers[type] = index
      home = @frame.reserve(storage)
      code.load(1).test(layout)
      enter(4, storage)
      code.load(1).cast(layout)
      code.op(5).load(2)
      enter(4)
      code.load(0).op(0x0f)
      leave
      default_instance(type)
      leave
      code.store(home)
      destination, fields = field_home(type, home)
      type.all_instance_vars.each do |key, variable|
        position = @plan.field_index(type, key)
        @builder.mark_mutable(fields, position)
        code.load(destination).load(0)
        field(type, key)
        write_value(variable.type) { code.load(destination).gc(2).u(fields).u(position).load(2) }
        code.gc(5).u(fields).u(position)
      end
      code.load(home).emit_into(body)
      @frame = caller
      index
    end

    private def condition(node : ASTNode) : Nil
      visit(node)
      type = node.type
      return if type == @program.bool
      if scalar?(type) || type.metaclass?
        @plan.storage(type)
        code.op(0x1a).i(1)
      elsif @plan.runtime_members(type).includes?(@program.bool)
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

    private def invoke(node : Call, read : DeferredRead?) : Nil
      targets = node.target_defs
      node.raise "wasm32-gc does not support unresolved call #{node.name}" unless targets && !targets.empty?
      receiver_type = node.obj.try(&.type?) || @frame.owner
      receiver = @frame.reserve(@plan.storage(receiver_type))
      @frame.types[receiver] = receiver_type
      if object = node.obj
        receiver_read = defer_read(receiver, receiver_type) if receiver_home?(node, targets, object)
        visit(object, read: receiver_read)
      elsif current = @frame.bindings["self"]?
        code.load(current)
      elsif receiver_type.is_a?(Program) || receiver_type.metaclass?
        code.null
      else
        raise Unsupported.new("a call to #{node.name} without a receiver")
      end
      code.store(receiver)
      if read && targets.size == 1 && inline_place?(targets.first) && (getter = targets.first.body).is_a?(InstanceVar)
        remember_field(read, receiver, targets.first.owner, getter.name)
      end
      # Direct methods copy at argument evaluation. Dispatch and proc
      # calls retain the locations until every argument has run.
      deferred = targets.size > 1 || proc_call?(targets.first)
      arguments = node.args.map_with_index do |argument, position|
        visit(argument) unless deferred
        index = @frame.reserve(@plan.storage(argument.type))
        @frame.types[index] = argument.type
        if deferred
          delayed = argument_home?(node, targets, argument, position.to_u32) ? defer_read(index, argument.type) : nil
          visit(argument, read: delayed)
        else
          transfer(argument)
        end
        code.store(index)
        index
      end
      dispatch(node, targets, receiver, arguments)
      code.op(0) if targets.size > 1 && node.type.no_return?
    end

    private def proc_call?(target : Def) : Bool
      body = target.body
      body.is_a?(Primitive) && body.name == "proc_call"
    end

    private alias LayoutTest = {UInt32, Array(Type)}

    # Decide eligibility before emitting any test. A later parameter may
    # rule out this definition even when the receiver type varies.
    private def overload_tests(node : Call, target : Def, receiver : UInt32, arguments : Array(UInt32)) : Array(LayoutTest)?
      tests = [] of LayoutTest
      unless static_receiver?(node, target, receiver)
        return unless add_layout_test(tests, receiver, target.owner)
      end
      arguments.each_with_index(0_u32) do |slot, index|
        # Native dispatch skips literal and numeric autocasts. In contrast,
        # one fixed proc can select a different target beside a varying value.
        next if node.args[index].supports_autocast?(!@program.has_flag?("no_number_autocast"))
        return unless add_layout_test(tests, slot, target.args[index].type)
      end
      tests
    end

    private def add_layout_test(tests : Array(LayoutTest), slot : UInt32, expected : Type) : Bool
      decision = @plan.match(@frame.types[slot], expected)
      if decision.is_a?(TypePlanner::ConstantMatch)
        decision.always?
      else
        tests << {slot, decision}
        true
      end
    end

    private def dispatch(node : Call, targets : Array(Def), receiver : UInt32, arguments : Array(UInt32)) : Nil
      # A direct call can convert a value to its sole parameter type.
      if targets.size == 1
        invoke_target(node, targets.first, receiver, arguments)
        return
      end

      # Preserve semantic specificity order. A definition with no tests
      # covers every remaining combination. Skip impossible definitions.
      choices = [] of {Def, Array(LayoutTest)}
      targets.each do |target|
        if tests = overload_tests(node, target, receiver, arguments)
          choices << {target, tests}
          break if tests.empty?
        end
      end
      node.raise "wasm32-gc does not support overload selection for #{node.name}" if choices.empty?
      choices.each_with_index(0_u32) do |choice, position|
        target, tests = choice
        last = position + 1_u32 == choices.size
        unless last
          tests.each_with_index(0_u32) do |test, index|
            test_layouts(test[0], test[1])
            code.op(0x71) unless index == 0_u32
          end
          enter(4, @plan.storage(node.type))
        end
        invoke_target(node, target, receiver, arguments, dispatched: true)
        code.op(5) unless last
      end
      (choices.size.to_u32 - 1_u32).times { leave }
    end

    # Returns whether *target* accepts the receiver without a runtime test.
    # A class method qualifies because the planner admits only known classes.
    private def static_receiver?(node : Call, target : Def, receiver : UInt32) : Bool
      actual = @frame.types[receiver]
      return true if target.owner == actual || target.owner.is_a?(Program)
      return false unless target.owner.metaclass?
      unless actual.metaclass? || !node.obj
        raise Unsupported.new("calling #{target.owner}.#{target.name} on #{actual}")
      end
      true
    end

    private def invoke_target(node : Call, target : Def, receiver : UInt32, arguments : Array(UInt32), *, dispatched : Bool = false) : Nil
      if target.is_a?(External)
        node.raise "wasm32-gc does not support lib call #{target.name}"
      end
      check_field_initializers(target.type) if target.new?
      if live_read?(receiver) || !static_receiver?(node, target, receiver)
        load_current(receiver, target.owner, saved_type: @frame.types[receiver])
        receiver = @frame.reserve(@plan.storage(target.owner))
        @frame.types[receiver] = target.owner
        code.store(receiver)
      end
      arguments = arguments.map_with_index do |slot, index|
        type = target.args[index].type
        copy = dispatched && !proc_call?(target) && has_struct?(@frame.types[slot]) && place?(node.args[index])
        next slot if type == @frame.types[slot] && !copy && !live_read?(slot)
        if live_read?(slot)
          load_current(slot, type, saved_type: @frame.types[slot])
          copy_value(type) if copy
        else
          code.load(slot)
          copy_value(@frame.types[slot]) if copy
          coerce(@frame.types[slot], type)
        end
        converted = @frame.reserve(@plan.storage(type))
        @frame.types[converted] = type
        code.store(converted)
        converted
      end
      primitive = target.body
      if primitive.is_a?(Primitive)
        case primitive.name
        when "allocate"
          check_field_initializers(target.type)
          default_instance(target.type)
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
          call_proc(node, target.owner, receiver, arguments)
          code.op(0) if target.type.no_return?
        when "wasm_gc_buffer_new", "wasm_gc_buffer_get", "wasm_gc_buffer_set",
             "wasm_gc_buffer_size", "wasm_gc_buffer_copy", "wasm_gc_string_bytes", "wasm_gc_string_new", "wasm_gc_string_size"
          buffer_operation(node, target, primitive.name, receiver, arguments)
        when "convert", "unchecked_convert"
          convert(target.owner, target.type, receiver, primitive.name == "convert")
        else
          node.raise "wasm32-gc does not support primitive #{primitive.name}"
        end
      elsif direct_constructor?(target, arguments)
        construct(target.type)
      elsif block = node.block
        return inline_block(node, target, block, receiver, arguments)
      else
        index = function(target)
        if target.owner.is_a?(Program) || target.owner.metaclass?
          code.null
        else
          code.load(receiver)
        end
        arguments.each { |argument| code.load(argument) }
        code.op(0x10).u(index)
        code.op(0) if target.type.no_return?
        copy_value(target.type) if target.type != node.type && !node.type.nil_type? && inline_place?(target)
      end
      coerce(target.type, node.type)
    end

    # Cleanup removes bare @field assignments from the class body. Native
    # allocation evaluates them, including inherited ones, before initialize.
    private def check_field_initializers(type : Type) : Nil
      current = type.devirtualize
      while current.is_a?(ClassType) || current.is_a?(GenericClassInstanceType)
        if initializers = current.instance_vars_initializers
          initializers.each do |initializer|
            initializer.value.raise "wasm32-gc does not support field initializers in type bodies"
          end
        end
        current = current.superclass
      end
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
      writes.each_with_index(0_u32) do |write, index|
        return false unless write.is_a?(Assign)
        field = write.target
        value = write.value
        return false unless field.is_a?(InstanceVar) && value.is_a?(Var)
        return false unless @plan.field_index(target.type, field.name) == index && value.name == definition.args[index].name
      end
      fields.values.each_with_index(0_u32) do |variable, index|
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
      frame = Frame.new(target.owner, count)
      frame.push_target(target, nil, target.type)
      frame.bindings["self"] = 0_u32
      frame.types[0_u32] = target.owner
      target.args.each_with_index(0_u32) do |arg, position|
        slot = position + 1_u32
        frame.bindings[arg.name] = slot
        frame.types[slot] = arg.type
      end
      body = Binary.new
      index = @builder.add_function(target.name, signature, frame.list_of_locals, body)
      @functions[target.object_id] = index
      caller = @frame
      @frame = frame
      prepare_method(target)
      function_result(target.body, target.type, returns_place: target.new? || inline_place?(target))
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

    private def write_string(fd : UInt8) : Nil
      text = @frame.reserve(@plan.storage(@program.string))
      bytes = @frame.reserve(HeapRef.new(BYTES))
      size = @frame.reserve(I32)
      code.store(text).load(text)
      field(@program.string, "@bytesize")
      code.store(size).load(text)
      field(@program.string, "@bytes")
      code.store(bytes).i(fd.to_i32).load(bytes).op(0xd4).i(0).load(size).op(0x10).u(@write)
      code.load(size).op(0x45)
      enter(4, I32)
      code.i(1).op(5).load(bytes).load(size).i(1).op(0x6b).gc(13).u(BYTES).i(10).op(0x47)
      leave
      enter(4)
      write_byte(fd, 10)
      leave
    end

    private def write_byte(fd : UInt8, value : UInt8) : Nil
      code.i(fd.to_i32).i(value.to_i32).i(1).gc(6).u(BYTES).i(0).i(1).op(0x10).u(@write)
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
      type = fallthrough_type(node)
      result = @frame.reserve(@plan.storage(type)) unless type.no_return?
      if cleanup_body = node.ensure
        defer_read(result, type) if result
        # The block delivers a fresh reason on every execution, including a
        # new iteration after next. Zero completes, -1 rethrows, positive
        # indices select saved branches. Only this outer try covers rescue/else.
        exception = @frame.reserve
        reason = @frame.reserve(I32)
        enter(2, I32)
        cleanup = Cleanup.new(code, [] of PendingExit, cleanup_body)
        @frame.list_of_cleanups << cleanup
        begin_catch
        handle_rescues(node, result)
        code.i(0).op(0x0c).u(code.depth(cleanup.branch))
        end_catch
        code.store(exception).i(-1)
        leave
        @frame.list_of_cleanups.pop
        code.store(reason)
        visit(cleanup_body, discarded: true)
        code.op(0x1a)
        code.load(reason).i(-1).op(0x46)
        enter(4)
        code.load(exception).op(8).u(@exception_tag)
        leave
        cleanup.list_of_exits.each_with_index(1_u32) do |pending, index|
          code.load(reason).i(index.to_i32).op(0x46)
          enter(4)
          resume_exit(pending)
          leave
        end
      else
        handle_rescues(node, result)
      end
      # An end instruction restores Wasm reachability even when every
      # preceding path transferred control. NoReturn has no dummy eqref.
      result ? load_current(result, type) : code.op(0)
    end

    private def handle_rescues(node : ExceptionHandler, result : UInt32?) : Nil
      alternative = node.else
      result_type = fallthrough_type(node)
      unless rescues = node.rescues
        handler_value(node.body, result_type, alternative ? nil : result)
        handler_value(alternative, result_type, result) if alternative
        return
      end

      exception = @frame.reserve
      enter(2, VOID, :handled)
      enter(2, VOID, :succeeded)
      begin_catch
      handler_value(node.body, result_type, alternative ? nil : result)
      code.op(0x0c).u(code.depth(:succeeded))
      end_catch
      code.store(exception)
      rescues.each do |handler|
        if types = handler.types
          code.i(0)
          types.each do |type|
            test_type(exception, @program.exception.virtual_type, type.type.instance_type)
            code.op(0x72)
          end
        else
          code.i(1)
        end
        enter(4)
        if identifier = handler.name
          slot = binding(identifier, handler.type)
          cell = @frame.captured_slots[slot]?
          code.load(slot) if cell
          code.load(exception)
          coerce(@program.object, @frame.types[slot])
          cell ? code.gc(5).u(cell).u(0) : code.store(slot)
        end
        handler_value(handler.body, result_type, result)
        code.op(0x0c).u(code.depth(:handled))
        leave
      end
      code.load(exception).op(8).u(@exception_tag)
      leave
      handler_value(alternative, result_type, result) if alternative
      leave
    end

    private def handler_value(expression : ASTNode, type : Type, result : UInt32?) : Nil
      if result
        read = @frame.deferred_reads[result]? unless fallthrough_type(expression).no_return?
        if read && !handler_home?(expression, type)
          code.i(0).store(read.selector)
          read = nil
        end
        visit_as(expression, type, read: read)
        code.store(result)
      else
        visit(expression, discarded: true)
        code.op(0x1a)
      end
    end
  end
end
