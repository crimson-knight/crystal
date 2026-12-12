class Crystal::TypeWorklist
  # The allocate primitive is cached per class. Inspect every calling node:
  # a user-written allocate can reuse the target of a generated .new.
  private def collect_fields : Nil
    records = @program.instantiation_records || return
    list_of_allocators = {} of Type => Def
    list_of_factories = Set(UInt64).new
    list_of_constructors = {} of Type => Array(Def)
    records.each do |id, call|
      if call.source_def.new?
        list_of_factories << id
        next
      end
      owner = call.receiver.instance_type
      next unless owner.is_a?(NonGenericClassType) || owner.is_a?(GenericClassInstanceType)
      next if owner.struct? || owner.extern? || owner.unbound? || owner.abstract?
      if call.receiver.metaclass? && call.source_def.name == "allocate"
        body = call.source_def.body
        next unless body.is_a?(Primitive) && body.name == "allocate"
        list_of_allocators[owner] = @recorder.list_of_targets[id]
      elsif !call.receiver.metaclass? && call.source_def.name == "initialize"
        (list_of_constructors[owner] ||= [] of Def) << @recorder.list_of_targets[id]
      end
    end
    list_of_allocators.each do |owner, allocator|
      next unless only_generated_factories?(allocator, list_of_factories)
      owner.instance_vars.each_value do |field|
        site = site_for(field.location)
        next unless site
        candidate = narrower_type(owner, field, list_of_constructors[owner]?)
        next unless candidate
        @list_of_entries << layout(owner, field, candidate, site)
      end
    end
  end

  private def only_generated_factories?(allocator : Def, list_of_factories : Set(UInt64)) : Bool
    seen = false
    allocator.each_observer do |observer|
      next unless observer.is_a?(Call)
      visitor = observer.parent_visitor? || return false
      caller = visitor.typed_def? || return false
      return false unless list_of_factories.includes?(caller.object_id)
      seen = true
    end
    seen
  end

  private def narrower_type(owner : Type, field : MetaTypeVar, constructors : Array(Def)?) : Type?
    return if field.uninitialized? || field.nil_reason
    # Pointer writes bypass the dependency list.
    field.each_observer { |observer| return if observer.is_a?(PointerOf) }
    # A declaration binds the variable to itself. That edge is neither an
    # observed write nor evidence that initialization happened.
    writes = field.dependencies.reject { |node| node.same?(field) }
    return if writes.empty?
    current = field.type? || return
    if current.is_a?(UnionType) && current.includes_type?(@program.nil_type)
      unless owner.has_instance_var_initializer?(field.name)
        # A descendant can replace initialize without calling super. Require
        # a shared initializer before recommending this change on a base.
        return unless owner.subclasses.empty?
        return unless constructors && !constructors.empty?
        return unless constructors.all? { |ctor| assigns_directly?(ctor.body, field.name) }
      end
      return if writes.any? { |node| !node.type? || node.type.includes_type?(@program.nil_type) }
      observed = Type.merge(writes)
      return if !observed || observed.no_return? || observed == current || observed.unbound?
      return observed
    end

    return unless current.is_a?(IntegerType)
    maximum = 0_u128
    writes.each do |value|
      bound = unsigned_bound(value)
      return unless bound
      maximum = bound if bound > maximum
    end
    candidate = case maximum
                when .<=(UInt8::MAX)  then @program.uint8
                when .<=(UInt16::MAX) then @program.uint16
                when .<=(UInt32::MAX) then @program.uint32
                when .<=(UInt64::MAX) then @program.uint64
                else                       @program.uint128
                end
    candidate unless current == candidate || candidate.bytes > current.bytes
  end

  private def assigns_directly?(node : ASTNode, label : String) : Bool
    # Only trust a straight-line prefix of simple assignments. A branch,
    # block or early return (even in the RHS) may bypass a later write.
    statements = node.is_a?(Expressions) ? node.expressions : [node]
    statements.each do |statement|
      return false unless statement.is_a?(Assign)
      case statement.value
      when Var, StringLiteral, SymbolLiteral, NumberLiteral, CharLiteral, BoolLiteral, NilLiteral
        target = statement.target
        return true if target.is_a?(InstanceVar) && target.name == label
      else
        return false
      end
    end
    false
  end

  # A signed parameter has no bound just because one caller passed a small
  # literal. A checked unsigned conversion before widening does provide one.
  private def unsigned_bound(value : ASTNode) : UInt128?
    type = value.type?
    return unless type.is_a?(IntegerType)
    if value.is_a?(NumberLiteral)
      number = value.integer_value
      return number.to_u128 if number >= 0
      return
    end
    return type.range[1].to_u128 if type.unsigned?
    return unless value.is_a?(Call) && value.args.empty?
    return unless value.name.in?("to_i", "to_i16", "to_i32", "to_i64", "to_i128")
    receiver = value.obj
    return unless receiver
    input = receiver.type?
    return unless input.is_a?(IntegerType) && input.unsigned? && input.bytes < type.bytes
    input.range[1].to_u128
  end

  private def layout(owner : Type, field : MetaTypeVar, candidate : Type, site : Site) : Entry
    # Rebuild an anonymous layout in the hierarchy typer's context. Subtracting
    # field widths would miss padding before the next field and at the tail.
    typer = @program.llvm_typer
    original = typer.llvm_struct_type(owner, wants_size: true)
    elements = original.struct_element_types
    index = owner.index_of_instance_var(field.name) || raise Crystal::Error.new("Missing instance variable #{field.name}")
    elements[index + 1] = typer.llvm_embedded_type(candidate, wants_size: true) # element 0 is the type id
    narrower = original.context.struct(elements, packed: owner.packed?)
    before = typer.size_of(original)
    after = typer.size_of(narrower)
    entry = Entry.new("ivar", "#{owner}##{field.name}", site)
    entry.current_type = field.type.to_s
    entry.list_of_suggestions << candidate.to_s
    entry.instance_bytes = before
    entry.narrowed_bytes = after
    entry.allocated_bytes = allocated = granules(before)
    entry.narrowed_allocated_bytes = narrowed = granules(after)
    entry.bytes_saved = allocated - narrowed if allocated > narrowed
    entry
  end

  private def granules(bytes : UInt64) : UInt64
    (bytes + 15_u64) & ~15_u64
  end
end
