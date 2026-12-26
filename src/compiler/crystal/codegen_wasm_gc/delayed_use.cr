# crystal: strict

class Crystal::WasmGC::Lowering
  # A later consumer can use a saved value, reread a proven location,
  # or need a representation the managed target cannot promise.
  private enum ReadChoice : UInt8
    Snapshot
    Home
    Unproven
  end

  # The expected type is the type at the transfer, after dispatch.
  private record Consumer, type : Type, observes : Bool, updates_receiver : Bool = false

  # Collect effects only across the interval between evaluation and use.
  # A call can update a field or a captured cell. A direct assignment at
  # the end of a sequence proves the last type stored in a local. A write
  # nested in a condition or closure may leave either type in the slot.
  private class Accesses < Visitor
    getter variables = Set(String).new
    getter writes = {} of String => Type?
    getter fields = Set(String).new
    getter written_fields = Set(String).new
    getter? has_call = false
    getter? uses_self = false
    getter? calls_self = false

    # Record accesses in the expression, including attached blocks.
    def visit(node : ASTNode) : Bool
      case node
      when Assign
        destination = node.target
        if destination.is_a?(Var)
          @writes[destination.name] = nil
        elsif destination.is_a?(InstanceVar)
          @written_fields << destination.name
        end
      when Var
        @variables << node.name
        @uses_self = true if node.name == "self"
      when InstanceVar
        @fields << node.name
        @uses_self = true
      when Yield
        @has_call = true
      when Call
        @has_call = true
        receiver = node.obj
        if !receiver || (receiver.is_a?(Var) && receiver.name == "self")
          @calls_self = true
          @uses_self = true
        end
        if targets = node.target_defs
          targets.each do |target|
            field = target.body
            @fields << field.name if field.is_a?(InstanceVar)
          end
        end
      end
      true
    end

    # Append a sequenced expression in evaluation order.
    def append(node : ASTNode) : Nil
      if node.is_a?(Expressions)
        node.expressions.each { |expression| append(expression) }
      elsif node.is_a?(Call) && !node.block && !node.block_arg && !node.named_args
        # A completed ordinary call evaluated its receiver and each
        # argument. Only an uncaptured local can rely on this order.
        visit(node)
        node.obj.try { |object| append(object) }
        node.args.each { |argument| append(argument) }
      else
        node.accept(self)
        if node.is_a?(Assign) && (destination = node.target).is_a?(Var)
          @writes[destination.name] = node.value.type?
        end
      end
    end
  end

  private def captured_home?(name : String) : Bool
    return false unless slot = @frame.bindings[name]?
    @frame.captured_slots.has_key?(slot)
  end

  private def local_type(name : String) : Type?
    if slot = @frame.bindings[name]?
      @frame.types[slot]?
    else
      @frame.variables.try(&.[name]?).try(&.type?)
    end
  end

  private def mixed_home?(type : Type?) : Bool
    type ? type.remove_indirection.is_a?(MixedUnionType) : false
  end

  # All delayed transfers use this decision, including transfers without
  # a possible writer. The list of expressions that preserve a location
  # is closed. Other expressions can proceed only with a proven snapshot.
  private def read_choice(value : ASTNode, later : Accesses, consumers : Array(Consumer), *, restricted : Bool = false) : ReadChoice
    return ReadChoice::Snapshot unless value.type?.try(&.passed_by_value?)
    return ReadChoice::Snapshot if !later.has_call? && later.written_fields.empty? && later.writes.empty?
    case value
    when Expressions
      last = value.expressions.last?
      return last ? read_choice(last, later, consumers, restricted: restricted) : ReadChoice::Snapshot
    when If
      result = ReadChoice::Snapshot
      {value.then, value.else}.each do |arm|
        next unless arm.type?
        choice = read_choice(arm, later, consumers, restricted: restricted || arm.type != value.type)
        return choice if choice.unproven?
        result = choice if choice.home?
      end
      return result
    when Var
      name = value.name
      storage = local_type(name) || value.type
      return ReadChoice::Snapshot unless mixed_home?(storage)
      indirect = captured_home?(name) && later.has_call?
      return ReadChoice::Snapshot unless indirect || later.writes.has_key?(name)
      written = later.writes[name]? unless indirect
    when InstanceVar
      storage = @frame.owner.lookup_instance_var(value.name).type
      return ReadChoice::Snapshot unless mixed_home?(storage) && (later.written_fields.includes?(value.name) || later.has_call?)
    when Call
      targets = value.target_defs
      if targets && targets.size == 1 && inline_place?(target = targets.first) && (field = target.body).is_a?(InstanceVar)
        storage = target.owner.lookup_instance_var(field.name).type
        return ReadChoice::Snapshot unless mixed_home?(storage) && (later.written_fields.includes?(field.name) || later.has_call?)
      elsif value.block || targets.try(&.any? { |target_def| inline_place?(target_def) })
        return composite_choice(value, later)
      else
        return ReadChoice::Snapshot
      end
    else
      return composite_choice(value, later)
    end
    return ReadChoice::Unproven if restricted
    return ReadChoice::Snapshot unless consumers.any?(&.observes)
    replacements = @plan.runtime_members(written || storage)
    consumers.each do |consumer|
      next unless consumer.observes
      replacements.each do |member|
        next if compatible_read?(member, consumer)
        return ReadChoice::Unproven
      end
    end
    ReadChoice::Home
  end

  private def composite_choice(value : ASTNode, later : Accesses) : ReadChoice
    accesses = Accesses.new
    value.accept(accesses)
    accesses.fields.each do |name|
      return ReadChoice::Unproven if later.has_call? || later.written_fields.includes?(name)
    end
    accesses.variables.each do |name|
      next unless mixed_home?(local_type(name)) || mixed_home?(value.type?)
      if later.writes.has_key?(name) || (captured_home?(name) && later.has_call?)
        return ReadChoice::Unproven
      end
    end
    ReadChoice::Snapshot
  end

  private def compatible_read?(member : Type, consumer : Consumer) : Bool
    type = consumer.type
    test = @plan.match(member, type)
    return true if test.is_a?(TypePlanner::ConstantMatch) && test.always?
    return false unless @plan.copy_value?(member) && @plan.copy_value?(type) && same_payload_fields?(member, type)
    return true unless consumer.updates_receiver
    @plan.index(member)
    @plan.index(type)
    payload = @plan.payload_index(member)
    !!payload && payload == @plan.payload_index(type)
  end

  private def delayed_home?(value : ASTNode, later : Accesses, consumers : Array(Consumer), *, restricted : Bool = false) : Bool
    choice = read_choice(value, later, consumers, restricted: restricted)
    if choice.unproven?
      value.raise "wasm32-gc does not support a delayed read of #{value.type} across a possible replacement"
    end
    choice.home?
  end

  private def following(values : Array(ASTNode), first : UInt32) : Accesses
    effects = Accesses.new
    while first < values.size
      effects.append(values[first])
      first += 1_u32
    end
    effects
  end

  private def receiver_home?(call : Call, targets : Array(Def), value : ASTNode) : Bool
    return false unless value.type.passed_by_value?
    later = following(call.args, 0_u32)
    if block = call.block
      later.append(block.body)
    end
    consumers = targets.map do |target|
      access = Accesses.new
      target.body.accept(access)
      observes = access.uses_self? || target.body.is_a?(Primitive)
      Consumer.new(target.owner, observes, !access.written_fields.empty? || access.calls_self?)
    end
    delayed_home?(value, later, consumers, restricted: !!call.block)
  end

  private def literal_callee(receiver : ASTNode?) : ProcLiteral?
    return receiver if receiver.is_a?(ProcLiteral)
    return unless receiver.is_a?(Var)
    return unless slot = @frame.bindings[receiver.name]?
    return if @frame.captured_slots.has_key?(slot)
    @frame.proc_literals[slot]?
  end

  private def reads_argument?(call : Call, target : Def, position : UInt32) : Bool
    if proc_call?(target)
      literal = literal_callee(call.obj)
      return true unless literal
      target = literal.def
    end
    return true if target.body.is_a?(Primitive)
    return true unless parameter = target.args[position]?
    access = Accesses.new
    target.body.accept(access)
    access.variables.includes?(parameter.name)
  end

  private def argument_home?(call : Call, targets : Array(Def), expression : ASTNode, position : UInt32) : Bool
    return false unless expression.type.passed_by_value?
    later = following(call.args, position + 1_u32)
    consumers = targets.map do |target|
      Consumer.new(target.args[position].type, reads_argument?(call, target, position))
    end
    delayed_home?(expression, later, consumers)
  end

  private def yield_home?(node : Yield, block : Block, expression : ASTNode, position : UInt32, type : Type) : Bool
    return false unless expression.type.passed_by_value?
    later = following(node.exps, position + 1_u32)
    access = Accesses.new
    block.body.accept(access)
    parameter = block.args[position]
    consumer = Consumer.new(type, access.variables.includes?(parameter.name))
    delayed_home?(expression, later, [consumer], restricted: expression.type != type)
  end

  private def exit_home?(value : ASTNode, target : ExitTarget, result : Type) : Bool
    later = Accesses.new
    depth = @frame.list_of_cleanups.size.to_u32
    while depth > target.cleanup_depth
      depth -= 1_u32
      later.append(@frame.list_of_cleanups[depth].body)
    end
    delayed_home?(value, later, [Consumer.new(result, true)])
  end

  private def handler_home?(value : ASTNode, type : Type) : Bool
    later = Accesses.new
    later.append(@frame.list_of_cleanups.last.body)
    delayed_home?(value, later, [Consumer.new(type, true)], restricted: value.type != type)
  end
end
