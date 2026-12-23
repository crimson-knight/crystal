# crystal: strict

module Crystal::WasmGC
  # All layouts belong to the same recursion group. Type tests use the
  # engine's runtime types, so the first Crystal field lives at offset zero.
  class TypePlanner
    # Raised during layout so the visitor can attach the triggering source token.
    class UnsupportedLayout < Exception
    end

    private I32   = 0x7f_u8
    private EQREF = 0x6d_u8

    @type_indices = {} of Type => UInt32
    getter root_index : UInt32

    def initialize(@program : Program, @builder : ModuleBuilder)
      @root_index = @builder.add_struct(nil, [] of UInt8)
      @type_indices[@program.object] = @root_index
    end

    def storage(type : Type, packed : Bool = false) : Storage
      concrete = type.remove_alias.remove_typedef
      case concrete
      when IntegerType
        raise UnsupportedLayout.new("#{type} (unsupported number)") if concrete.bytes > 8
        return 0x78_u8 if packed && concrete.bytes == 1
        return 0x77_u8 if packed && concrete.bytes == 2
        concrete.bytes == 8 ? 0x7e_u8 : I32
      when FloatType
        concrete.bytes == 4 ? 0x7d_u8 : 0x7c_u8
      when BoolType, CharType, SymbolType
        I32
      when NilableType
        HeapRef.new(index(concrete.not_nil_type))
      when UnionType, NilType, Program, NoReturnType
        EQREF
      else
        return EQREF if concrete.metaclass? || concrete.is_a?(ModuleType) && !concrete.is_a?(ClassType)
        HeapRef.new(index(concrete))
      end
    end

    def index(type : Type) : UInt32
      concrete = type.remove_alias.remove_typedef.devirtualize
      if cached = @type_indices[concrete]?
        return cached
      end
      if concrete.is_a?(GenericClassType) && concrete.struct?
        raise UnsupportedLayout.new("copying #{concrete} without a finite struct layout")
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
      raise CompilerError.new("wasm32-gc: unknown field #{key} on #{type}")
    end

    def copy_value?(type : Type) : Bool
      concrete = type.remove_alias.remove_typedef
      concrete.struct? && !concrete.abstract? && !concrete.is_a?(PrimitiveType) && !concrete.proc? && !buffer_element(concrete)
    end

    private def buffer_element(type : Type) : Type?
      return unless type.is_a?(GenericClassInstanceType)
      return unless type.generic_type == @program.types["Buffer"]?
      type.type_vars["T"].type
    end

    # Selects sign or zero extension for packed struct and array loads.
    def load_opcode(type : Type, base : UInt8) : UInt32
      return base.to_u32 unless type.is_a?(IntegerType) && type.bytes < 4
      base.to_u32 + (type.signed? ? 1_u32 : 2_u32)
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
        type.all_instance_vars.values.map do |variable|
          field_type = variable.type? || raise UnsupportedLayout.new("field #{variable.name} of #{type} without a static layout")
          storage(field_type, packed: true)
        end
      end
    end
  end
end
