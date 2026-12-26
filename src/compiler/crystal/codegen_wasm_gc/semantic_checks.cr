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
        # Constructors check finalize even for a class with no finalizer.
        next if name == "finalize"
        # In String | Int32 and Proc | String queries, the missing arm is
        # known to be absent in both preludes. Char and String::Builder
        # have bytesize in the native library, so keep the receiver here.
        next if name == "bytesize" && concrete.is_a?(IntegerType)
        next if name == "call" && concrete == program.string
        available = macro_query ? !!concrete.has_def?(name) : !!concrete.filter_by_responds_to(name)
        next if available && !managed_helper?(name)
        builtin = prelude_type?(concrete, program)
        next if available && !builtin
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

    private def self.managed_helper?(name : String) : Bool
      case name
      when "wasm_bytes", "wasm_bytesize", "wasm_size", "to_buffer", "from_buffer", "from_prefix", "position_of", "key_index"
        true
      else
        false
      end
    end

    # A query on the class object can also depend on a missing library
    # method. Check the corresponding declaration and its resolved parents.
    # The four common root families use the narrower native lists above.
    private def self.prelude_type?(type : Type, program : Program) : Bool
      instance = type.instance_type.devirtualize
      partial_library?(instance, program) || instance.ancestors.any? { |ancestor| partial_library?(ancestor, program) }
    end

    private def self.partial_library?(type : Type, program : Program) : Bool
      owner = type.is_a?(GenericInstanceType) ? type.generic_type.as(Type) : type
      case owner
      when PrimitiveType, program.number, program.float, program.int, program.string,
           program.proc, program.array, program.hash_type, program.range, program.slice,
           program.regex, program.indexable, program.enumerable, program.tuple, program.named_tuple,
           program.static_array, program.pointer, program.enum
        true
      else
        owner == program.string.lookup_name("Builder")
      end
    end
  end
end
