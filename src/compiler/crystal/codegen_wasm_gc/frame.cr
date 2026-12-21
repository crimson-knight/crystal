# crystal: strict

module Crystal::WasmGC
  # The slot type is the join of all writes. A read can have a narrower type.
  class Frame
    getter list_of_locals = [] of Storage
    property bindings = {} of String => UInt32
    getter captured_slots = {} of UInt32 => UInt32
    getter types = {} of UInt32 => Type
    property variables : MetaVars?
    property block_results : Tuple(Type, Type)?

    property owner : Type
    property code = Instructions.new
    getter result : Type

    def initialize(@owner : Type, @parameter_count : UInt32, @result : Type)
    end

    def reserve(storage : Storage = 0x6d_u8) : UInt32
      index = @parameter_count + @list_of_locals.size.to_u32
      @list_of_locals << storage
      index
    end

    def slot(identifier : String) : UInt32
      @bindings[identifier]? || raise CompilerError.new("wasm32-gc: missing binding #{identifier}")
    end
  end
end
