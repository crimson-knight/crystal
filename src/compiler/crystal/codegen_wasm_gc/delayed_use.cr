# crystal: strict

class Crystal::WasmGC::Lowering
  private alias ReadChoice = DelayedRead::Choice
  private alias Site = DelayedRead::Site
  private alias Origin = DelayedRead::Origin
  private alias Interval = DelayedRead::Interval

  # Dispatch checks each possible observer after selecting on the old tag.
  record Consumer, type : Type, observes : Bool, updates_receiver : Bool = false
  private record Transfer, site : Site, intermediate : Type, result : Type, consumers : Array(Consumer), in_block : Bool = false

  # A definite final assignment is stronger than a conditional write. Only
  # the former can establish the type an uncaptured local will contain.
  private class Accesses < Visitor
    getter variables = Set(String).new
    getter writes = {} of String => Type?
    getter written_fields = Set(String).new
    getter? has_call = false
    getter? uses_self = false
    getter? calls_self = false
    getter? quiet = true
    getter? unknown = false
    getter? yields = false

    private def write(destination : ASTNode, type : Type?) : Nil
      case destination
      when Var
        @writes[destination.name] = type
      when InstanceVar
        @written_fields << destination.name
      when Underscore
      else
        @unknown = true
      end
    end

    # Account for the class even when its visitor has no special action.
    def record_kind(kind : DelayedRead::Syntax) : Nil
      @quiet = false unless kind.quiet?
      @unknown = true if kind.unknown?
    end

    # Until the entire chain has been checked, any effect may reach it.
    def interval : Interval
      return Interval::Unknown if @unknown
      @quiet ? Interval::Quiet : Interval::Write
    end

    # Inspect the entire syntax, including conditional arms and closures.
    def visit(node : ASTNode) : Bool
      record_kind(DelayedRead.syntax(node.class))
      case node
      when Assign
        write(node.target, nil)
      when TypeDeclaration
        write(node.var, nil) if node.value
      when Rescue
        if name = node.name
          @writes[name] = nil
        end
      when Var
        @variables << node.name
        @uses_self = true if node.name == "self"
      when InstanceVar
        @uses_self = true
      when Yield
        @yields = true
        @has_call = true
      when Call
        @has_call = true
        receiver = node.obj
        if !receiver || (receiver.is_a?(Var) && receiver.name == "self")
          @calls_self = true
          @uses_self = true
        end
      end
      true
    end

    # Append an expression evaluated unconditionally, in source order.
    def append(node : ASTNode) : Nil
      if node.is_a?(Expressions) && node.class == Expressions
        node.expressions.each { |expression| append(expression) }
      elsif node.is_a?(Call) && !node.block && !node.block_arg && !node.named_args
        visit(node)
        node.obj.try { |object| append(object) }
        node.args.each { |argument| append(argument) }
      else
        node.accept(self)
        if node.is_a?(Assign)
          write(node.target, node.value.type?)
        elsif node.is_a?(TypeDeclaration) && (value = node.value)
          write(node.var, value.type?)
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

  # Scan the lexical body, including writes following a call in a loop.
  # A caller's captured binding cannot use this proof.
  private def fixed_local?(name : String) : Bool
    return false unless @frame.bindings.has_key?(name)
    return false if captured_home?(name)
    @frame.list_of_targets.reverse_each do |target|
      scope = target.node
      case scope
      when Def
        lexical_body = scope.body
      when Block
        return false unless variable = @frame.variables.try(&.[name]?)
        return false unless variable.belongs_to?(scope)
        lexical_body = scope.body
      else
        next
      end
      body = Accesses.new
      lexical_body.accept(body)
      return !body.unknown? && !body.writes.has_key?(name)
    end
    false
  end

  private def local_interval(name : String, later : Accesses) : Interval
    return Interval::Write if later.writes.has_key?(name) || (captured_home?(name) && later.has_call?)
    return Interval::Write if later.yields? && !fixed_local?(name)
    Interval::Separate
  end

  # A reference receiver has already been evaluated. A struct receiver
  # instead denotes a place, including each enclosing struct and self.
  private def stable_owner?(object : ASTNode?, owner : Type, later : Accesses) : Bool
    return true unless owner.passed_by_value?
    return local_interval("self", later).separate? unless object
    return false if DelayedRead.syntax(object.class).unknown?
    case object
    when Var
      local_interval(object.name, later).separate?
    when InstanceVar
      stable_field?(object.name, @frame.owner, later) && stable_owner?(nil, @frame.owner, later)
    when Call
      return false if object.block
      return false unless targets = object.target_defs
      return true if targets.size > 0 && targets.all? { |target| !inline_place?(target) }
      return false unless targets.size == 1 && (field = targets.first.body).is_a?(InstanceVar)
      stable_field?(field.name, targets.first.owner, later) && stable_owner?(object.obj, targets.first.owner, later)
    when Expressions
      !!((last = object.expressions.last?) && stable_owner?(last, owner, later))
    else
      false
    end
  end

  # struct_writer overwrites a concrete struct field recursively. Only
  # storage that can change layout can detach that field from its parent.
  private def stable_field?(name : String, owner : Type, later : Accesses) : Bool
    return true unless later.has_call? || later.written_fields.includes?(name)
    @plan.copy_value?(owner.lookup_instance_var(name).type)
  end

  # A nested expression cannot supply a deferred address. The only
  # supported projections are the explicit arms of a handler, a one-yield
  # relay and simple field readers. Each must prove every possible place
  # independent of the later operations.
  private def separate?(value : ASTNode, later : Accesses) : Bool
    kind = DelayedRead.syntax(value.class)
    return false if kind.unknown?
    return true if kind.literal?
    case value
    when Var
      local_interval(value.name, later).separate?
    when InstanceVar
      !later.has_call? && !later.written_fields.includes?(value.name) && stable_owner?(nil, @frame.owner, later)
    when Expressions
      !!((last = value.expressions.last?) && separate?(last, later))
    when If
      separate?(value.then, later) && separate?(value.else, later)
    when ExceptionHandler
      normal = value.else || value.body
      return false unless separate?(normal, later)
      return false if (handlers = value.rescues) && handlers.any? { |handler| !separate?(handler.body, later) }
      true
    when Call
      return false unless (targets = value.target_defs) && !targets.empty?
      if block = value.block
        return false unless targets.size == 1 && (body = targets.first.body).is_a?(Yield) && body.exps.empty?
        return false unless block.args.empty?
        return separate?(block.body, later)
      end
      targets.all? do |target|
        field = target.body
        field.is_a?(InstanceVar) && !later.has_call? && !later.written_fields.includes?(field.name) &&
          stable_owner?(value.obj, target.owner, later)
      end
    else
      false
    end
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

  # Gather a single set of facts for all five transfer sites. A conditional
  # arm also crosses its join, even if the outer result later narrows again.
  private def read_choice(value : ASTNode, later : Accesses, use : Transfer, *, converted : Bool = false) : ReadChoice
    source = fallthrough_type(value)
    return ReadChoice::Unproven if source.no_return?
    origin = DelayedRead.syntax(value.class).origin
    interval = later.interval
    storage = nil
    written = nil
    if !origin.unknown? && !interval.unknown?
      if !source.passed_by_value?
        origin = Origin::Fresh
      elsif !interval.quiet?
        case value
        when Expressions
          if last = value.expressions.last?
            return read_choice(last, later, use, converted: converted || fallthrough_type(last) != source)
          end
        when FileNode
          return read_choice(value.node, later, use, converted: converted || fallthrough_type(value.node) != source)
        when VisibilityModifier
          return read_choice(value.exp, later, use, converted: converted || fallthrough_type(value.exp) != source)
        when If
          result = ReadChoice::Snapshot
          {value.then, value.else}.each do |arm|
            arm_type = fallthrough_type(arm)
            next if arm_type.no_return?
            choice = read_choice(arm, later, use, converted: converted || arm_type != source)
            return choice if choice.unproven?
            result = choice if choice.home?
          end
          return result
        when Var
          origin = Origin::Place
          storage = local_type(value.name) || source
          interval = local_interval(value.name, later)
          if later.yields? && interval.separate?
            origin = Origin::Fixed
            interval = Interval::Callback
          elsif !later.yields? && !(captured_home?(value.name) && later.has_call?)
            written = later.writes[value.name]?
          end
        when InstanceVar
          origin = Origin::Place
          storage = @frame.owner.lookup_instance_var(value.name).type
          if !stable_owner?(nil, @frame.owner, later)
            interval = Interval::ReplacedParent
          elsif !later.has_call? && !later.written_fields.includes?(value.name)
            interval = Interval::Separate
          end
        when Call
          targets = value.target_defs
          if !value.block && targets && !targets.empty? && targets.all? { |target| !inline_place?(target) }
            origin = Origin::Fresh
          elsif !value.block && targets && targets.size == 1 && inline_place?(target = targets.first) && (field = target.body).is_a?(InstanceVar)
            origin = Origin::Place
            storage = target.owner.lookup_instance_var(field.name).type
            if !stable_owner?(value.obj, target.owner, later)
              interval = Interval::ReplacedParent
            elsif !later.has_call? && !later.written_fields.includes?(field.name)
              interval = Interval::Separate
            end
          elsif separate?(value, later)
            interval = Interval::Separate
          end
        when ExceptionHandler
          interval = Interval::Separate if separate?(value, later)
        end
      end
    end

    compatible = false
    if storage && interval.write?
      members = @plan.runtime_members(written || storage)
      compatible = use.consumers.all? do |consumer|
        !consumer.observes || members.all? { |member| compatible_read?(member, consumer) }
      end
    end
    expected = DelayedRead::Consumer.new(use.site, source, use.intermediate, use.result,
      observes: use.consumers.any?(&.observes), compatible: compatible, in_block: use.in_block || converted)
    DelayedRead.decide(origin, interval, expected)
  end

  private def delayed_home?(value : ASTNode, later : Accesses, use : Transfer) : Bool
    return false unless value.type.passed_by_value?
    choice = read_choice(value, later, use)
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
      observes = access.uses_self? || access.unknown? || target.body.is_a?(Primitive)
      Consumer.new(target.owner, observes, access.unknown? || !access.written_fields.empty? || access.calls_self?)
    end
    delayed_home?(value, later, Transfer.new(Site::Receiver, value.type, value.type, consumers, !!call.block))
  end

  private def reads_argument?(call : Call, target : Def, position : UInt32) : Bool
    if proc_call?(target)
      return true unless literal = call.obj.as?(ProcLiteral)
      target = literal.def
    end
    return true if target.body.is_a?(Primitive)
    return true unless parameter = target.args[position]?
    access = Accesses.new
    target.body.accept(access)
    access.unknown? || access.variables.includes?(parameter.name)
  end

  # An indirect call can reach any closure. Collect only the positions
  # observed anywhere in the module. Result adapters forward these same
  # arguments. Even a body emitted after the call can invalidate a proof.
  @observed_positions = Set(UInt32).new
  @closure_arity = 0_u32
  @unused_positions = {} of UInt32 => ASTNode

  private def observe_closure(definition : Def) : Nil
    access = Accesses.new
    definition.body.accept(access)
    definition.args.each_with_index(0_u32) do |arg, position|
      if access.unknown? || access.variables.includes?(arg.name)
        @observed_positions << position
      end
    end
    count = definition.args.size.to_u32
    @closure_arity = count if count > @closure_arity
  end

  private def check_unused_positions : Nil
    @unused_positions.each do |position, value|
      unless unused_position?(position)
        value.raise "wasm32-gc does not support a delayed read of #{value.type} across a possible replacement"
      end
    end
  end

  private def unused_position?(position : UInt32) : Bool
    position < @closure_arity && !@observed_positions.includes?(position)
  end

  private def argument_home?(call : Call, targets : Array(Def), expression : ASTNode, position : UInt32) : Bool
    return false unless expression.type.passed_by_value?
    later = following(call.args, position + 1_u32)
    consumers = targets.map do |target|
      Consumer.new(target.args[position].type, reads_argument?(call, target, position))
    end
    use = Transfer.new(Site::Argument, expression.type, expression.type, consumers)
    if !call.obj.is_a?(ProcLiteral) && targets.size == 1 && proc_call?(targets.first) &&
       read_choice(expression, later, use).unproven?
      @unused_positions[position] ||= expression
      consumers[0] = Consumer.new(consumers.first.type, false)
    end
    delayed_home?(expression, later, use)
  end

  private def yield_home?(node : Yield, block : Block, expression : ASTNode, position : UInt32, type : Type) : Bool
    return false unless expression.type.passed_by_value?
    later = following(node.exps, position + 1_u32)
    access = Accesses.new
    block.body.accept(access)
    parameter = block.args[position]
    consumer = Consumer.new(type, access.unknown? || access.variables.includes?(parameter.name))
    delayed_home?(expression, later, Transfer.new(Site::YieldArgument, type, type, [consumer]))
  end

  private def exit_home?(value : ASTNode, target : ExitTarget, intermediate : Type, result : Type) : Bool
    later = Accesses.new
    depth = @frame.list_of_cleanups.size.to_u32
    while depth > target.cleanup_depth
      depth -= 1_u32
      later.append(@frame.list_of_cleanups[depth].body)
    end
    delayed_home?(value, later, Transfer.new(Site::Exit, intermediate, result, [Consumer.new(intermediate, true)]))
  end

  private def handler_home?(value : ASTNode, type : Type) : Bool
    later = Accesses.new
    later.append(@frame.list_of_cleanups.last.body)
    delayed_home?(value, later, Transfer.new(Site::Handler, type, type, [Consumer.new(type, true)]))
  end
end
