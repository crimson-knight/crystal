# crystal: strict

# Plans WebAssembly GC storage for Crystal types.
module Crystal::WasmGC
  # :nodoc:
  # Signals a value or conversion that the managed target cannot represent.
  # Lowering reports it at the source expression that needs it.
  class Unsupported < Exception
  end

  # Assigns heap layouts in a single recursion group. Uses engine type tests
  # so the first payload field has index zero.
  # A module or an unspecialized generic can contain unrelated layouts.
  # Such a value retains the runtime type of the concrete instance.
  class TypePlanner
    private I32   = 0x7f_u8
    private EQREF = 0x6d_u8

    @type_indices = {} of Type => UInt32
    @runtime_members = {} of Type => Array(Type)
    @scalar_layouts = {} of Array(Storage) => UInt32
    @payload_indices = {} of Type => UInt32
    # Returns the zero-based heap type index of `Object`.
    getter root_index : UInt32

    # Registers the root object layout in *builder* for *program*.
    def initialize(@program : Program, @builder : ModuleBuilder)
      @root_index = @builder.add_struct(nil, [] of Storage)
      @type_indices[@program.object] = @root_index
    end

    # Returns the concrete alternatives of a cleaned semantic type. The
    # frontend expands virtuals and modules inside unions. Cache the result
    # for the lifetime of this lowering and treat the returned array as shared.
    def runtime_members(type : Type) : Array(Type)
      concrete = type.remove_alias.remove_typedef
      @runtime_members[concrete] ||= begin
        expanded = concrete.remove_indirection
        expanded.is_a?(MultiType) ? expanded.concrete_types : [expanded] of Type
      end
    end

    # A constant answer consumes no run-time test. A nonempty list names
    # the layouts to test, with Nil represented by a null reference.
    enum ConstantMatch : UInt8
      Always
      Never
    end

    # Returns whether the source always or never matches the requested
    # runtime type, or the concrete heap types that decide between them.
    # Each proc signature is distinct even if a result can be discarded.
    def match(source : Type, target : Type) : ConstantMatch | Array(Type)
      source = source.remove_alias.remove_typedef
      target = target.remove_alias.remove_typedef
      return ConstantMatch::Always if source == target
      available = runtime_members(source)
      return ConstantMatch::Never if available.empty?
      candidates = [] of Type
      collect_layouts(target, candidates)
      candidates.select! { |candidate| available.any? { |member| matches_layout?(member, candidate) } }
      return ConstantMatch::Never if candidates.empty?
      if available.all? { |member| candidates.any? { |candidate| matches_layout?(member, candidate) } }
        return ConstantMatch::Always
      end
      candidates
    end

    # A class has a single heap root that includes its subclasses. A module
    # or a generic family can have several independent implementations.
    private def collect_layouts(type : Type, candidates : Array(Type)) : Nil
      type = type.remove_alias.remove_typedef.devirtualize
      if type.is_a?(UnionType)
        type.union_types.each { |member| collect_layouts(member, candidates) }
      elsif shared_reference?(type)
        runtime_members(type).each do |member|
          next if member == type || shared_reference?(member)
          candidates << member unless candidates.includes?(member)
        end
      else
        candidates << type unless candidates.includes?(type)
      end
    end

    # Follow the same parent chain as #index. A boxed primitive or proc
    # only matches another boxed primitive or proc of exactly its own type.
    private def matches_layout?(member : Type, target : Type) : Bool
      member = member.remove_alias.remove_typedef.devirtualize
      return true if member == target
      return false if member.nil_type? || target.is_a?(PrimitiveType | ProcInstanceType)
      parent = member.superclass
      while parent
        return true if parent == target
        parent = parent.superclass
      end
      false
    end

    private def shared_reference?(type : Type) : Bool
      # A lib is its own namespace, with neither fields nor a metaclass
      # value. Leave the source-level refusal to the expression visitor.
      type.module? || type.is_a?(LibType) || type.devirtualize.is_a?(GenericClassType)
    end

    # Returns the stack representation or, when *packed*, the field or array
    # element representation. Raises `Unsupported` for a type without one.
    def storage(type : Type, packed : Bool = false) : Storage
      concrete = type.remove_alias.remove_typedef
      check(concrete)
      case concrete
      when IntegerType
        return 0x78_u8 if packed && concrete.bytes == 1
        return 0x77_u8 if packed && concrete.bytes == 2
        concrete.bytes == 8 ? 0x7e_u8 : I32
      when FloatType
        concrete.bytes == 4 ? 0x7d_u8 : 0x7c_u8
      when BoolType, CharType, SymbolType
        I32
      when NilableType
        member = concrete.not_nil_type.remove_alias.remove_typedef
        shared_reference?(member) ? EQREF : HeapRef.new(index(member))
      when UnionType, NilType, Program, NoReturnType
        EQREF
      else
        return EQREF if concrete.metaclass? || shared_reference?(concrete)
        HeapRef.new(index(concrete))
      end
    end

    # Returns the zero-based heap type index, reserving the layout before
    # resolving recursive fields. Raises `Unsupported` for a type or field
    # without a layout and `ArgumentError` for incompatible inherited fields.
    def index(type : Type) : UInt32
      concrete = type.remove_alias.remove_typedef.devirtualize
      if cached = @type_indices[concrete]?
        return cached
      end
      check(concrete)
      if shared_reference?(concrete) || concrete.is_a?(UnionType) || concrete.metaclass?
        raise Unsupported.new("one heap layout for #{type}")
      end
      if element = buffer_element(concrete)
        slot = element == @program.uint8 ? 0_u32 : @builder.add_array(storage(element, packed: true))
      else
        parent = concrete.superclass
        parent_index = parent ? index(parent) : @root_index
        slot = @type_indices[concrete] = @builder.reserve_type
        members = fields(concrete)
        if shared_payload?(concrete, members)
          payload = @scalar_layouts[members] ||= @builder.add_struct(nil, members)
          @payload_indices[concrete] = payload
          members = [HeapRef.new(payload, false)] of Storage
        end
        @builder.add_struct(parent_index, members, mutable: false, slot: slot)
      end
      @type_indices[concrete] = slot
    end

    # Returns the separate mutable field layout of a registered struct
    # that can change tag during a call. Ordinary values store fields inline.
    def payload_index(type : Type) : UInt32?
      @payload_indices[type.remove_alias.remove_typedef.devirtualize]?
    end

    # The outer type keeps the dispatch tag. A fieldless abstract parent
    # permits its concrete children to hold the same mutable scalar layout.
    private def shared_payload?(type : Type, members : Array(Storage)) : Bool
      return false if members.empty? || !copy_value?(type)
      return false unless parent = type.superclass
      return false unless type.all_instance_vars.values.all? { |field| field.type.is_a?(PrimitiveType) && !field.type.nil_type? }
      # An abstract family can appear as a virtual type without an explicit
      # union. A nonempty inherited field prefix must remain inline.
      if parent != @program.struct
        return parent.abstract? && parent.struct? && parent.all_instance_vars.empty?
      end
      @program.unions.each_value do |union|
        next unless union.is_a?(MixedUnionType) && union.union_types.includes?(type)
        return true if union.union_types.any? { |other| other != type && copy_value?(other) }
      end
      false
    end

    # Returns the zero-based field index for *key*, including the inherited
    # prefix. Raises `Unsupported` for an unknown field.
    def field_index(type : Type, key : String) : UInt32
      concrete = type.remove_alias.remove_typedef.devirtualize
      case concrete
      when @program.string
        return 0_u32 if key == "@bytes"
        return 1_u32 if key == "@bytesize"
      when PrimitiveType
        return 0_u32 if key == "@value"
      when ProcInstanceType
        return 0_u32 if key == "@function"
        return 1_u32 if key == "@environment"
      else
        if position = concrete.index_of_instance_var(key)
          return position.to_u32
        end
      end
      raise Unsupported.new("field #{key} on #{type}")
    end

    # Lists the types without a layout. A class value has no representation, so
    # only one that is known at compile time is safe to accept.
    private def check(type : Type) : Nil
      if type.is_a?(GenericClassInstanceType) && type.generic_type == @program.types["Buffer"]? && !type.all_instance_vars.empty?
        raise Unsupported.new("user fields on the managed Buffer type")
      end
      case type
      when VirtualMetaclassType
        refuse_class_value(type)
      when UnionType
        refuse_class_value(type) if type.union_types.any?(&.metaclass?)
        type.union_types.each { |member| check(member) }
      when IntegerType
        raise Unsupported.new("#{type} (unsupported number)") if type.bytes > 8
      when VoidType, EnumType, SimdVectorType, PointerInstanceType, StaticArrayInstanceType,
           TupleInstanceType, NamedTupleInstanceType, ReferenceStorageType
        raise Unsupported.new("values of type #{type}")
      end
    end

    private def refuse_class_value(type : Type) : NoReturn
      raise Unsupported.new("class values that vary at runtime: #{type}")
    end

    # Returns whether a concrete value needs its own struct when transferred.
    def copy_value?(type : Type) : Bool
      concrete = type.remove_alias.remove_typedef
      concrete.struct? && !concrete.abstract? && !concrete.is_a?(PrimitiveType) && !concrete.proc? && !buffer_element(concrete)
    end

    # Returns the element type declared by a managed buffer, or nil for
    # another type. The call argument can have a narrower static type.
    def buffer_element(type : Type) : Type?
      return unless type.is_a?(GenericClassInstanceType)
      return unless type.generic_type == @program.types["Buffer"]?
      type.type_vars["T"].type
    end

    # Returns the load subopcode for the given storage width and signedness.
    # Uses base 2 for struct fields and 11 for array elements.
    def load_opcode(type : Type, base : UInt8) : UInt8
      return base unless type.is_a?(IntegerType) && type.bytes < 4
      base + (type.signed? ? 1_u8 : 2_u8)
    end

    private def fields(type : Type) : Array(Storage)
      case type
      when @program.string
        [HeapRef.new(0_u32, false), I32] of Storage
      when PrimitiveType
        [storage(type, packed: true)] of Storage
      when ProcInstanceType
        [0x70_u8, EQREF] of Storage
      else
        type.all_instance_vars.values.map { |variable| storage(variable.type, packed: true) }
      end
    end
  end
end
