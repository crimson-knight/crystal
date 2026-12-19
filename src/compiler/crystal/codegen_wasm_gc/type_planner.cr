# crystal: strict

module Crystal::WasmGC
  # Maps the front end's concrete types to indices in one module's recursion
  # group. A struct's type index doubles as its runtime tag in field zero.
  # References are nullable eqrefs, so a recursive field never forces its own
  # type to be planned while its owner is still under construction.
  class TypePlanner
    private I32   = 0x7f_u8
    private F64   = 0x7c_u8
    private EQREF = 0x6d_u8

    @type_indices = {} of Type => UInt32

    # Returns the shared header type for boxed values and managed objects.
    getter root_index : UInt32

    # The host ABI reserves type zero for a mutable packed byte array.
    def initialize(@program : Program, @builder : ModuleBuilder)
      @root_index = @builder.add_struct(nil, [I32])
      @type_indices[@program.object] = @root_index
    end

    # Plans ancestors first, so a subclass always extends an existing prefix.
    def index(type : Type) : UInt32
      concrete = storage_type(type)
      if cached = @type_indices[concrete]?
        return cached
      end

      if element = buffer_element(concrete)
        slot = element == @program.uint8 ? 0_u32 : @builder.add_array(EQREF)
      else
        parent = concrete.superclass
        parent_index = parent ? index(parent) : @root_index
        slot = @builder.add_struct(parent_index, fields(concrete))
      end
      @type_indices[concrete] = slot
    end

    # Resolves the compiler's field key to an index after the runtime tag.
    def field_index(type : Type, key : String) : UInt32
      concrete = storage_type(type)
      case concrete
      when @program.string
        return 1_u32 if key == "@bytes"
      when PrimitiveType
        return 1_u32 if key == "@value"
      when ProcInstanceType
        return 1_u32 if key == "@function"
        return 2_u32 if key == "@environment"
      when NamedTupleInstanceType
        if position = concrete.name_index(key.lchop('@'))
          return position.to_u32 + 1_u32
        end
      when TupleInstanceType
        if position = key.lchop('@').to_u32?
          return position + 1_u32 if position < concrete.size.to_u32
        end
      else
        unless buffer_element(concrete)
          if position = concrete.index_of_instance_var(key)
            return position.to_u32 + 1_u32
          end
        end
      end
      raise CompilerError.new("wasm32-gc: unknown field #{key} on #{type}")
    end

    # Counts payload fields only. Buffer elements live in a GC array.
    def field_count(type : Type) : UInt32
      concrete = storage_type(type)
      case concrete
      when @program.string, PrimitiveType
        1_u32
      when ProcInstanceType
        2_u32
      when TupleInstanceType, NamedTupleInstanceType
        concrete.size.to_u32
      else
        buffer_element(concrete) ? 0_u32 : concrete.all_instance_vars_count.to_u32
      end
    end

    # Identifies by-value aggregates that need a fresh struct on assignment.
    def copy_value?(type : Type) : Bool
      # A union's common ancestor can be an abstract struct, such as Int.
      # Copying that header alone would discard the dynamic payload.
      concrete = type.remove_alias.remove_typedef
      concrete.struct? && !concrete.abstract? && !concrete.is_a?(PrimitiveType) && !concrete.proc? && !buffer_element(concrete)
    end

    private def buffer_element(type : Type) : Type?
      return unless type.is_a?(GenericClassInstanceType)
      return unless type.generic_type == @program.types["Buffer"]?
      type.type_vars["T"].type
    end

    private def fields(type : Type) : Array(UInt8)
      case type
      when FloatType
        [I32, F64]
      when IntegerType, BoolType, CharType, SymbolType
        [I32, I32]
      when ProcInstanceType
        [I32, 0x70_u8, EQREF] # funcref followed by the captured environment
      else
        Array(UInt8).new(field_count(type) + 1_u32) { |position| position == 0 ? I32 : EQREF }
      end
    end

    private def storage_type(type : Type) : Type
      concrete = type.remove_alias.remove_typedef.devirtualize
      case concrete
      when NilType
        @program.object
      when UnionType
        shared_ancestor(concrete)
      when PointerInstanceType
        raise CompilerError.new("wasm32-gc: unsupported pointer #{type}")
      when NonGenericClassType, GenericClassInstanceType, IntegerType, FloatType, BoolType, CharType, SymbolType
        concrete
      else
        raise CompilerError.new("wasm32-gc: no managed layout for #{type}")
      end
    end

    # Nil uses ref.null. A non-null arm keeps its own runtime tag even when
    # the union's static view is a common ancestor.
    private def shared_ancestor(union : UnionType) : Type
      candidate = nil
      union.union_types.each do |member|
        next if member.nil_type?
        concrete = storage_type(member)
        if current = candidate
          until concrete.implements?(current)
            parent = current.superclass || return @program.object
            current = parent
          end
          candidate = current
        else
          candidate = concrete
        end
      end
      candidate || @program.object
    end
  end
end
