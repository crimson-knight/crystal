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
      check_query(node, type, node.name, program, macro_query: false)
    end

    # Check a resolved runtime or macro query before it becomes a Boolean
    # literal. A program-defined method wins over a missing inherited one.
    def self.check_query(node : ASTNode, type : Type, name : String, program : Program, *, macro_query : Bool) : Nil
      type = type.remove_indirection
      members = type.is_a?(MultiType) ? type.concrete_types : [type] of Type
      members.each do |member|
        concrete = member.remove_alias.remove_typedef
        # The constructor checks finalize even for a class with no finalizer.
        next if name == "bytesize" || name == "call" || name == "finalize"
        builtin = prelude_type?(concrete, program)
        available = macro_query ? !!concrete.has_def?(name) : !!concrete.filter_by_responds_to(name)
        next if available && !(builtin && (name.starts_with?("wasm_") || name == "to_buffer"))
        next unless builtin || inherited_native_method?(concrete, name, program)
        query = macro_query ? "has_method?" : "responds_to?"
        node.raise "wasm32-gc does not support #{query}(:#{name}) on #{concrete} with the managed prelude"
      end
    end

    # Generate the four comparisons from the pinned native prelude, keeping
    # methods added by the compiler or its specs out of the guest decision.
    private macro native_name_in(family, name)
      {% rows = read_file("#{__DIR__}/native_methods.tsv").lines.map(&.split('\t')) %}
      case {{name}}
      when {{rows.select { |row| row[0] == family }.map(&.last).splat}}
        true
      else
        false
      end
    end

    private def self.inherited_native_method?(type : Type, name : String, program : Program) : Bool
      if type.metaclass?
        native_name_in("class", name)
      elsif type.struct?
        native_name_in("struct", name)
      elsif type.implements?(program.exception)
        native_name_in("exception", name)
      else
        native_name_in("reference", name)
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
