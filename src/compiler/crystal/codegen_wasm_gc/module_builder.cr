# crystal: strict
require "./binary"

# Assigns module indices in declaration order. Keeps each function open until
# encoding so a recursive call can reference a function still being lowered.
class Crystal::WasmGC::ModuleBuilder
  private alias PendingFunction = Tuple(UInt32, Array(UInt8), Binary)

  @list_of_types = [] of Binary
  @struct_fields = {} of UInt32 => Array(UInt8)
  @void_signatures = {} of UInt32 => Bool
  @list_of_imports = [] of Binary
  @list_of_functions = [] of PendingFunction
  @list_of_tags = [] of Binary
  @list_of_globals = [] of Binary
  @exports = {} of String => UInt32
  @list_of_declarations = [] of UInt32
  @list_of_segments = [] of Binary
  @list_of_names = [] of String
  @has_byte_array = false

  # Declares a GC array with mutable elements. Index zero is reserved for
  # the host byte array whenever a function uses the host reference type.
  def add_array(element : UInt8) : UInt32
    entry = Binary.new
    entry.byte(0x5e)
    field(entry, element)
    @has_byte_array = element == 0x78 if @list_of_types.empty?
    register(entry)
  end

  # Declares an extensible struct. Mutable fields are invariant, including
  # the type identifier and every field inherited from the optional parent.
  def add_struct(parent : UInt32?, fields : Array(UInt8)) : UInt32
    unless fields.first? == 0x7f
      raise ArgumentError.new("WasmGC field zero must be an i32 type_id")
    end
    entry = Binary.new
    entry.byte(0x50)
    if parent
      prefix = @struct_fields[parent]? || raise ArgumentError.new("Unknown WasmGC parent")
      prefix.each_with_index do |field_type, index|
        unless fields[index]? == field_type
          raise ArgumentError.new("WasmGC subtype changes inherited field #{index}")
        end
      end
      entry.byte(1)
      entry.unsigned(parent)
    else
      entry.byte(0)
    end
    entry.byte(0x5f)
    entry.unsigned(fields.size.to_u32)
    fields.each { |field_type| field(entry, field_type) }
    index = register(entry)
    @struct_fields[index] = fields.dup
    index
  end

  # Declares a function type. The special 0x64 entry expands to (ref 0).
  def add_signature(params : Array(UInt8), results : Array(UInt8)) : UInt32
    entry = Binary.new
    entry.byte(0x60)
    types(entry, params)
    types(entry, results)
    index = register(entry)
    @void_signatures[index] = results.empty?
    index
  end

  # Reserves an imported function before assigning any local function indices.
  def add_import(module_name : String, field_name : String, signature : UInt32) : UInt32
    unless @list_of_functions.empty?
      raise ArgumentError.new("WasmGC imports must precede functions")
    end
    check_signature(signature)
    entry = Binary.new
    entry.vector(module_name.to_slice)
    entry.vector(field_name.to_slice)
    entry.byte(0)
    entry.unsigned(signature)
    index = @list_of_names.size.to_u32
    @list_of_imports << entry
    @list_of_names << field_name
    index
  end

  # Reserves an index and retains the supplied locals and body until encode.
  # The writer adds the local declarations and final function end.
  def add_function(function_name : String, signature : UInt32, locals : Array(UInt8), body : Binary) : UInt32
    check_signature(signature)
    index = @list_of_names.size.to_u32
    @list_of_functions << {signature, locals, body}
    @list_of_names << function_name
    index
  end

  # Exposes a previously registered function by its UTF-8 export name.
  def add_export(export_name : String, index : UInt32) : Nil
    check_function(index)
    raise ArgumentError.new("Duplicate WasmGC export #{export_name}") if @exports.has_key?(export_name)
    @exports[export_name] = index
  end

  # Declares a tag whose function signature describes its payload.
  def add_tag(signature : UInt32) : UInt32
    check_signature(signature)
    raise ArgumentError.new("WasmGC tag must have no results") unless @void_signatures[signature]
    entry = Binary.new
    entry.byte(0)
    entry.unsigned(signature)
    index = @list_of_tags.size.to_u32
    @list_of_tags << entry
    index
  end

  # Adds a global initialized by a constant expression, excluding its final end.
  def add_global(value_type : UInt8, initializer : Binary, mutable : Bool = true) : UInt32
    raise ArgumentError.new("Missing WasmGC global initializer") if initializer.bytes.empty?
    entry = Binary.new
    value(entry, value_type)
    entry.byte(mutable ? 1_u8 : 0_u8)
    entry.raw(initializer.bytes)
    entry.byte(0x0b)
    index = @list_of_globals.size.to_u32
    @list_of_globals << entry
    index
  end

  # Makes a function addressable with ref.func using a declarative segment.
  def declare_function(index : UInt32) : Nil
    check_function(index)
    @list_of_declarations << index unless @list_of_declarations.includes?(index)
  end

  # Snapshots a passive data segment for array.new_data.
  def add_data(payload : Bytes) : UInt32
    entry = Binary.new
    entry.byte(1)
    entry.vector(payload)
    index = @list_of_segments.size.to_u32
    @list_of_segments << entry
    index
  end

  # Writes sections in WebAssembly order. Tag and data count precede the
  # sections that consume them, despite their larger numeric section IDs.
  def encode : Bytes
    output = Binary.new
    output.raw(Bytes[0, 0x61, 0x73, 0x6d, 1, 0, 0, 0])
    unless @list_of_types.empty?
      output.section(1) do |group|
        group.byte(1)
        group.byte(0x4e)
        group.unsigned(@list_of_types.size.to_u32)
        @list_of_types.each { |entry| group.raw(entry.bytes) }
      end
    end
    entries(output, 2, @list_of_imports)
    unless @list_of_functions.empty?
      output.section(3) do |functions|
        functions.unsigned(@list_of_functions.size.to_u32)
        @list_of_functions.each { |function| functions.unsigned(function[0]) }
      end
    end
    entries(output, 13, @list_of_tags)
    entries(output, 6, @list_of_globals)
    unless @exports.empty?
      output.section(7) do |exports|
        exports.unsigned(@exports.size.to_u32)
        @exports.each do |export_name, index|
          exports.vector(export_name.to_slice)
          exports.byte(0)
          exports.unsigned(index)
        end
      end
    end
    unless @list_of_declarations.empty?
      output.section(9) do |elements|
        elements.raw(Bytes[1, 3, 0]) # one declarative segment of function indices
        elements.unsigned(@list_of_declarations.size.to_u32)
        @list_of_declarations.each { |index| elements.unsigned(index) }
      end
    end
    unless @list_of_segments.empty?
      output.section(12) { |count| count.unsigned(@list_of_segments.size.to_u32) }
    end
    unless @list_of_functions.empty?
      output.section(10) do |code|
        code.unsigned(@list_of_functions.size.to_u32)
        @list_of_functions.each do |_, locals, body|
          function = Binary.new
          function.unsigned(locals.size.to_u32)
          locals.each do |local_type|
            function.byte(1)
            value(function, local_type)
          end
          function.raw(body.bytes)
          function.byte(0x0b)
          code.vector(function.bytes)
        end
      end
    end
    entries(output, 11, @list_of_segments)
    unless @list_of_names.empty?
      output.section(0) do |custom|
        custom.vector("name".to_slice)
        custom.section(1) do |names|
          names.unsigned(@list_of_names.size.to_u32)
          @list_of_names.each_with_index do |function_name, index|
            names.unsigned(index.to_u32)
            names.vector(function_name.to_slice)
          end
        end
      end
    end
    output.bytes
  end

  private def entries(output : Binary, id : UInt8, records : Array(Binary)) : Nil
    return if records.empty?
    output.section(id) do |section|
      section.unsigned(records.size.to_u32)
      records.each { |entry| section.raw(entry.bytes) }
    end
  end

  private def register(entry : Binary) : UInt32
    index = @list_of_types.size.to_u32
    @list_of_types << entry
    index
  end

  private def check_signature(signature : UInt32) : Nil
    raise ArgumentError.new("Unknown WasmGC signature #{signature}") unless @void_signatures.has_key?(signature)
  end

  private def check_function(index : UInt32) : Nil
    raise ArgumentError.new("Unknown WasmGC function #{index}") if index >= @list_of_names.size
  end

  private def field(entry : Binary, field_type : UInt8) : Nil
    if field_type == 0x78 || field_type == 0x77
      entry.byte(field_type)
    else
      value(entry, field_type)
    end
    entry.byte(1)
  end

  private def types(entry : Binary, list_of_types : Array(UInt8)) : Nil
    entry.unsigned(list_of_types.size.to_u32)
    list_of_types.each { |value_type| value(entry, value_type) }
  end

  private def value(entry : Binary, value_type : UInt8) : Nil
    case value_type
    when 0x64
      raise ArgumentError.new("WasmGC host reference requires byte array at index zero") unless @has_byte_array
      entry.raw(Bytes[0x64, 0])
    when 0x7b..0x7f, 0x6a..0x70
      entry.byte(value_type)
    else
      raise ArgumentError.new("Invalid WasmGC value type #{value_type}")
    end
  end
end
