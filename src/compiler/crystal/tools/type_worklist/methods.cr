class Crystal::TypeWorklist
  # A source location can host several definitions from one macro expansion.
  # Keep the actual definition identity until after comparing signatures.
  private record MethodKey, site : Site, subject : String
  private record Shape, definition : UInt64, receiver : Type, names : Array(String), block_result : Type?, families : Array(Type)
  private record Copy, target : Def, call : InstantiationRecord

  private def collect_methods : Nil
    records = @program.instantiation_records || return
    list_of_methods = {} of MethodKey => Array(Copy)
    records.each do |id, call|
      source = call.source_def
      site = site_for(source.location)
      next unless site
      key = MethodKey.new(site, method_label(source))
      (list_of_methods[key] ||= [] of Copy) << Copy.new(@recorder.list_of_targets[id], call)
    end

    list_of_methods.each do |key, copies|
      next if copies.size == 1 && fully_restricted?(copies.first)
      @list_of_entries << summarize(key, copies)
    end
  end

  private def fully_restricted?(copy : Copy) : Bool
    source = copy.call.source_def
    declared_result = source.return_type || return false
    return false if copy.call.named_args || copy.call.owned_by_call?
    scope = source.owner.instance_type
    receiver = copy.call.receiver.instance_type
    if block = source.block_arg
      restriction = block.restriction || return false
      declared_block = scope.lookup_type?(restriction, self_type: receiver, allow_typeof: false)
      return false unless declared_block && declared_block.remove_alias == copy.target.block_arg.try(&.type?)
    end
    result = scope.lookup_type?(declared_result, self_type: receiver, allow_typeof: false)
    return false unless result
    # The lookup unwraps a plain alias but returns a recursive one as an `AliasType`.
    resolved_result = result.remove_alias
    return false unless resolved_result == copy.target.type?
    return false if resolved_result.abstract? || resolved_result.is_a?(UnionType)
    return false unless source.args.size == copy.call.arg_types.size
    source.args.each_with_index do |argument, index|
      restriction = argument.restriction || return false
      declared = scope.lookup_type?(restriction, self_type: receiver, allow_typeof: false)
      return false unless declared && declared.remove_alias == copy.call.arg_types[index]
    end
    true
  rescue Crystal::CodeError
    # A restriction that requires a free variable or typeof isn't proven exact.
    false
  end

  private def method_label(source : Def) : String
    owner = source.owner
    return "::#{source.name}" if owner.is_a?(Program) || owner.is_a?(FileModule)
    if owner.metaclass?
      "#{owner.instance_type.to_s(generic_args: false)}.#{source.name}"
    else
      "#{owner.to_s(generic_args: false)}##{source.name}"
    end
  end

  private def summarize(key : MethodKey, copies : Array(Copy)) : Entry
    receivers = copies.map(&.call.receiver).uniq!
    entry = Entry.new("method", key.subject, key.site, copies.size.to_u32, receivers.size.to_u32)
    list_of_groups = {} of Shape => Set(Array(Type))
    copies.each do |copy|
      call = copy.call
      named = call.named_args
      names = named ? named.map(&.name) : [] of String
      types = named ? call.arg_types + named.map(&.type) : call.arg_types
      arguments = signature(names, types.map(&.to_s))
      block = call.block_type
      suffix = block ? " &-> #{block}" : ""
      suffix = " [call-owned block]" if call.owned_by_call?
      entry.list_of_signatures << "#{call.receiver}#{arguments}#{suffix} -> #{copy.target.type?}"
      if call.owned_by_call?
        entry.list_of_suggestions << arguments
        next
      end
      shape = Shape.new(call.source_def.object_id, call.receiver, names, block, types.map { |type| family(type) })
      (list_of_groups[shape] ||= Set(Array(Type)).new) << types
    end

    list_of_groups.each do |shape, variants|
      list_of_types = variants.to_a
      covered = true
      suggestions = shape.families.map_with_index do |group, index|
        alternatives = list_of_types.map { |types| types[index] }
        if suggestion = covering_type(group, alternatives)
          suggestion
        else
          covered = false
          alternatives.map(&.to_s).uniq!.sort!.join(" | ")
        end
      end
      entry.list_of_suggestions << signature(shape.names, suggestions)
      # Every surviving shape still needs one copy. A union fallback means
      # no single primitive covers the full domain of the inputs.
      if variants.size > 1 && covered
        entry.participating_copies += variants.size.to_u32
        entry.copies_avoided += variants.size.to_u32 - 1_u32
      end
    end
    entry.list_of_signatures.sort!
    entry.list_of_suggestions.uniq!.sort!
    entry
  end

  private def signature(names : Array(String), types : Array(String)) : String
    offset = types.size - names.size
    names.each_with_index { |label, index| types[offset + index] = "#{label}: #{types[offset + index]}" }
    "(#{types.join(", ")})"
  end

  # Preserve nonnumeric types, including type arguments and mixed unions.
  private def family(type : Type) : Type
    return @program.int if type.is_a?(IntegerType)
    return @program.float if type.is_a?(FloatType)
    if type.is_a?(UnionType)
      return @program.int if type.union_types.all?(IntegerType)
      return @program.float if type.union_types.all?(FloatType)
    end
    type
  end

  private def covering_type(group : Type, types : Array(Type)) : String?
    return group.to_s unless group == @program.int || group == @program.float
    members = types.flat_map { |type| type.is_a?(UnionType) ? type.union_types : [type] }
    if group == @program.float
      return members.includes?(@program.float64) ? "Float64" : "Float32"
    end
    # A signed destination needs an extra bit for every unsigned source.
    signed = members.any? { |type| type.is_a?(IntegerType) && type.signed? }
    bits = members.max_of do |type|
      next 0_u8 unless type.is_a?(IntegerType)
      (type.bytes * 8 + (signed && type.unsigned? ? 1 : 0)).to_u8
    end
    width = {8_u8, 16_u8, 32_u8, 64_u8, 128_u8}.find { |size| size >= bits }
    return unless width
    "#{signed ? "Int" : "UInt"}#{width}"
  end
end
