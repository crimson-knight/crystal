# crystal: strict

module Crystal::WasmGC
  # Inspect the resolved operand while a target-dependent constant still
  # has its original expression and location.
  module SemanticChecks
    # Only scalar sizes and alignments are shared by the managed prelude.
    # Raises a source error for a type with no supported byte layout.
    def self.check_layout(node : SizeOf | AlignOf, type : Type?) : Nil
      resolved = type.try &.remove_alias.remove_typedef
      case resolved
      when IntegerType
        return if resolved.bytes <= 8
      when FloatType, BoolType, CharType, SymbolType
        return
      end
      node.raise "wasm32-gc does not support the memory layout of #{resolved || node.exp}"
    end

    # A missing method in a partial standard library cannot prove that a
    # native receiver lacks it. Check each alternative before folding.
    def self.check_query(node : RespondsTo, program : Program) : Nil
      type = node.obj.type?.try &.remove_indirection
      return unless type
      members = type.is_a?(MultiType) ? type.concrete_types : [type] of Type
      members.each do |member|
        concrete = member.remove_alias.remove_typedef
        next unless prelude_type?(concrete, program)
        name = node.name
        # The two preludes agree on byte counts and callable members.
        # Both forms of the compiler-generated constructor also query
        # finalize, which the built-in containers lack in both preludes.
        next if name == "bytesize" || name == "call" || name == "finalize"
        if concrete.filter_by_responds_to(name) && !name.starts_with?("wasm_") && name != "to_buffer"
          next
        end
        node.raise "wasm32-gc does not support responds_to?(:#{name}) on #{concrete} with the managed prelude"
      end
    end

    private def self.prelude_type?(type : Type, program : Program) : Bool
      return true if type == program.string || type.is_a?(PrimitiveType | ProcInstanceType)
      if type.is_a?(GenericClassInstanceType)
        return type.generic_type == program.array || type.generic_type == program.hash_type
      end
      false
    end
  end
end
