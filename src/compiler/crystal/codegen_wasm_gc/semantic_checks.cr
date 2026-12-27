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

    # Checks the original receiver before the frontend folds a query.
    # Checking a module's includers here could turn an unrelated class
    # method into evidence about a declaration on the module itself.
    def self.check_query(node : RespondsTo, program : Program) : Nil
      type = node.obj.type? || node.raise "wasm32-gc does not support a method query without a receiver type"
      check_query(node, type, node.name, program, macro_query: false)
    end

    # Raises at *node* when a missing native method can change the answer.
    def self.check_query(node : ASTNode, type : Type, name : String, program : Program, *, macro_query : Bool) : Nil
      receiver = type.remove_alias.remove_typedef
      if receiver.is_a?(UnionType)
        receiver.union_types.each { |member| check_query(node, member, name, program, macro_query: macro_query) }
        return
      end

      # The compiler may narrow a virtual receiver at runtime. A missing
      # answer on any of its possible members must be safe on that member.
      if !macro_query && receiver.is_a?(VirtualType | VirtualMetaclassType)
        members = receiver.concrete_types
        unless members.empty?
          members.each { |member| check_query(node, member, name, program, macro_query: false) }
          return
        end
      end

      available = if macro_query || receiver.module?
                    receiver.has_def?(name)
                  else
                    !!receiver.filter_by_responds_to(name)
                  end
      return if available && !managed_helper?(name)

      owner = receiver.instance_type.devirtualize
      return if !receiver.metaclass? && verified_absence?(owner, name, program, macro_query: macro_query)

      if sources = program.wasm_gc_sources
        if sources.application?(owner) && owner.ancestors.all? { |parent| root?(parent, program) || sources.application?(parent) }
          return if available || !native_name?(name)
        end
      end

      query = macro_query ? "has_method?" : "responds_to?"
      node.raise "wasm32-gc does not support #{query}(:#{name}) on #{receiver} with the managed prelude"
    end

    # A user declaration can inherit these compiler roots without losing
    # the proof of absence provided by the complete native catalog.
    private def self.root?(type : Type, program : Program) : Bool
      type == program.object || type == program.reference || type == program.value ||
        type == program.struct || type == program.exception
    end

    private def self.native_name?(name : String) : Bool
      {% begin %}
        {% rows = read_file("#{__DIR__}/native_methods.tsv").lines.map(&.split('\t')).select { |row| row.size == 2 } %}
        case name
        when {{rows.map(&.last).uniq.splat}}
          true
        else
          false
        end
      {% end %}
    end

    # The native generator checks these precise negative answers. A nested
    # type with the same spelling cannot inherit the top-level type's proof.
    private def self.verified_absence?(owner : Type, name : String, program : Program, *, macro_query : Bool) : Bool
      # A generic family is sufficient for the container runtime control.
      # A macro must have evidence for its precise concrete receiver.
      return false if macro_query && owner.is_a?(GenericClassType | GenericInstanceType)
      declaration = owner.is_a?(GenericInstanceType) ? owner.generic_type : owner
      {% for row in read_file("#{__DIR__}/native_methods.tsv").lines.map(&.split('\t')) %}
        {% if row[0] == "absent" %}
          return true if name == {{row[2]}} && declaration == program.types[{{row[1]}}]?
        {% end %}
      {% end %}
      false
    end

    private def self.managed_helper?(name : String) : Bool
      case name
      when "wasm_bytes", "wasm_bytesize", "wasm_size", "to_buffer", "from_buffer", "from_prefix", "position_of", "key_index"
        true
      else
        false
      end
    end
  end

  # Captures the names that existed before the first application declaration.
  # The compiler supplies the exact require it prepended to the user's input.
  class QuerySources
    @entry : Require?
    @library = Set(NamedType).new

    # Begins an unresolved prelude. Every negative query is uncertain here.
    def initialize(@entry : Require)
    end

    # Records the prelude once, after the last nested require has returned.
    def finish(node : Require, program : Program) : Nil
      return unless node.same?(@entry)
      program.types.each_value { |type| @library << type }
      @entry = nil
    end

    # Returns true for a declared application type outside library namespaces.
    def application?(type : Type) : Bool
      return false if @entry
      declaration = type.is_a?(GenericInstanceType) ? type.generic_type : type
      return false unless declaration.is_a?(NamedType) && declaration.locations
      return false if @library.includes?(declaration)
      declaration.each_namespace do |ancestor|
        return false if @library.includes?(ancestor)
      end
      true
    end
  end
end

class Crystal::Program
  # Tracks the source of declarations for managed method queries only.
  property wasm_gc_sources : WasmGC::QuerySources?
end
