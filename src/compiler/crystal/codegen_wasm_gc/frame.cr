# crystal: strict

module Crystal::WasmGC
  # Holds one function's parameters, local indices and current lexical bindings.
  class Frame
    getter list_of_locals = [] of UInt8
    property bindings = {} of String => UInt32
    getter captured_slots = {} of UInt32 => UInt32
    property owner : Type
    property code = Instructions.new

    def initialize(@owner : Type, @parameter_count : UInt32)
    end

    # Reserves a local after the function's parameters.
    def reserve(storage : UInt8 = 0x6d_u8) : UInt32
      index = @parameter_count + @list_of_locals.size.to_u32
      @list_of_locals << storage
      index
    end

    # Looks up or declares a source variable in this frame.
    def slot(identifier : String) : UInt32
      @bindings[identifier] ||= reserve
    end
  end
end
