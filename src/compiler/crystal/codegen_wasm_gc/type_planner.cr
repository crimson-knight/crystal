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

    # Returns whether every runtime alternative fits the proposed overload
    # directly. A proc adapter changes the signature, hence the type ID.
    def matches_overload?(actual : Type, expected : Type) : Bool
      return false unless actual.implements?(expected)
      runtime_members(actual).all? do |member|
        if member.is_a?(ProcInstanceType)
          runtime_members(expected).includes?(member)
        else
          member.implements?(expected)
        end
      end
    end

    private def shared_reference?(type : Type) : Bool
      type.module? || type.is_a?(GenericClassType)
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
        @builder.add_struct(parent_index, fields(concrete), mutable: false, slot: slot)
      end
      @type_indices[concrete] = slot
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

    private def buffer_element(type : Type) : Type?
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
