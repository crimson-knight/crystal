# crystal: strict

class Crystal::WasmGC::Lowering
  # A mixed union keeps the signature of its incoming proc. A nullable
  # proc instead has one declared signature, so it needs conversion now.
  # A reader may be compiled before any of the writes that feed it.
  record ProcRead, index : UInt32, source : MixedUnionType, frame : Frame, body : Binary
  @proc_reads = {} of ProcInstanceType => ProcRead
  @stored_procs = Set(ProcInstanceType).new

  private def convert_for_storage(source : Type, destination : Type) : Nil
    actual = source.remove_alias.remove_typedef
    target = destination.remove_alias.remove_typedef
    if target.is_a?(MixedUnionType) && actual.is_a?(ProcInstanceType | MixedUnionType) && actual != target
      incoming = proc_types(actual).select { |member| adapted_proc_type(member, target) }
      unless incoming.empty?
        raise Unsupported.new("using #{actual} as #{target}") unless convertible?(actual, target)
        incoming.each { |member| @stored_procs << member }
        return
      end
    end
    coerce(source, destination)
  end

  # Each destination has one reader, resolved after all reachable bodies
  # have registered their writes. Exact procs pass through unchanged.
  private def narrow_proc(source : MixedUnionType, target : ProcInstanceType) : Nil
    proc_types(source).each { |member| @stored_procs << member }
    reader = @proc_reads[target] ||= begin
      body = Binary.new
      frame = Frame.new(@program, 1_u32)
      signature = @builder.add_signature([EQ] of Storage, [@plan.storage(target)] of Storage)
      index = @builder.add_function("narrow_proc", signature, frame.list_of_locals, body)
      ProcRead.new(index, source, frame, body)
    end
    code.op(0x10).u(reader.index)
  end

  private def emit_proc_reads : Nil
    caller = @frame
    @proc_reads.each do |target, reader|
      @frame = reader.frame
      candidates = @stored_procs.to_a.select { |member| member != target && member.implements?(target) }
      code.load(0)
      if candidates.empty?
        code.cast(@plan.index(target))
      else
        adapt_members(reader.source, target, candidates)
      end
      code.emit_into(reader.body)
    end
    @frame = caller
  end

  # A mixed union can change both its payload and its concrete member
  # while an exit runs cleanup or while later arguments run. The snapshot
  # still selects the overload. Read the selected location at transfer.
  private def defer_read(slot : UInt32, type : Type) : DeferredRead?
    return unless type.passed_by_value?
    selector = @frame.reserve(I32)
    code.i(0).store(selector)
    @frame.deferred_reads[slot] = DeferredRead.new(selector, [] of ValueHome)
  end

  private def remember_home(read : DeferredRead, slot : UInt32, type : Type, field : {UInt32, UInt32}? = nil) : Nil
    return unless type.remove_indirection.is_a?(MixedUnionType)
    read.list_of_homes << ValueHome.new(slot, type, field)
    code.i(read.list_of_homes.size).store(read.selector)
  end

  private def remember_field(read : DeferredRead, receiver : UInt32, owner : Type, identifier : String) : Nil
    type = owner.lookup_instance_var(identifier).type
    remember_home(read, receiver, type, {@plan.index(owner), @plan.field_index(owner, identifier)})
  end

  private def live_read?(slot : UInt32) : Bool
    if read = @frame.deferred_reads[slot]?
      !read.list_of_homes.empty?
    else
      false
    end
  end

  # Evaluate each expression only once. A saved receiver remains the
  # owner of its field even if its original binding is assigned again.
  private def load_current(slot : UInt32, type : Type, *, saved_type : Type = type) : Nil
    read = @frame.deferred_reads[slot]?
    unless read && !read.list_of_homes.empty?
      code.load(slot)
      coerce(saved_type, type)
      return
    end
    read.list_of_homes.each_with_index(1_u32) do |home, index|
      code.load(read.selector).i(index.to_i32).op(0x46)
      enter(4, @plan.storage(type))
      code.load(home.slot)
      if field = home.field
        code.cast(field[0]).gc(2).u(field[0]).u(field[1])
      elsif cell = @frame.captured_slots[home.slot]?
        code.gc(2).u(cell).u(0)
      end
      read_payload(home.type, type, slot, saved_type)
      code.op(5)
    end
    code.load(slot)
    coerce(saved_type, type)
    read.list_of_homes.each { leave }
  end

  # Test the current tag before narrowing. An overload selected by the
  # original tag may ignore its argument. In that case the saved value
  # remains valid even if another member has replaced the payload.
  private def read_payload(source : Type, target : Type, slot : UInt32, saved_type : Type) : Nil
    decision = @plan.match(source, target)
    if decision.is_a?(TypePlanner::ConstantMatch) && decision.always?
      coerce(source, target)
      return
    end
    value = @frame.reserve(@plan.storage(source))
    code.store(value)
    members = @plan.runtime_members(source).select do |member|
      member != target && @plan.copy_value?(target) && @plan.copy_value?(member) && same_payload_fields?(member, target)
    end
    members.each do |member|
      index = @plan.index(member)
      code.load(value).test(index)
      enter(4, @plan.storage(target))
      payload = @plan.payload_index(member)
      if payload && payload == @plan.payload_index(target)
        code.load(value).cast(index).gc(2).u(index).u(0).gc(0).u(@plan.index(target))
      else
        member.all_instance_vars.each do |identifier, _|
          code.load(value).cast(index)
          field(member, identifier)
        end
        construct(target)
      end
      code.op(5)
    end
    if decision.is_a?(Array(Type))
      test_layouts(value, decision)
      enter(4, @plan.storage(target))
      code.load(value)
      coerce(source, target)
      code.op(5)
    end
    code.load(slot)
    coerce(saved_type, target)
    leave if decision.is_a?(Array(Type))
    members.each { leave }
  end

  # A read-only view may also copy a reference field of exactly the same
  # type. Writes need a shared payload, checked before emitting the access.
  private def same_payload_fields?(source : Type, target : Type) : Bool
    fields = source.all_instance_vars.values.map(&.type)
    fields.all? { |type| scalar?(type) || (type.class? && !type.struct?) } &&
      fields == target.all_instance_vars.values.map(&.type)
  end
end
