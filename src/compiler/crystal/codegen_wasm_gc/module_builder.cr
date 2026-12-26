# crystal: strict
require "./binary"

# Assigns zero-based indices in declaration order and keeps function bodies
# open until encoding so recursive calls can use their own indices.
# Type indices identify concrete members in the module's recursion group.
# Inheritance keeps the layout of every parent field intact.
class Crystal::WasmGC::ModuleBuilder
  private alias Vector = Array(Storage)
  private alias PendingFunction = Tuple(UInt32, Vector, Binary)
  # :nodoc:
  # Stores a parent type index, field storage types and one mutability flag per field.
  record Layout, parent : UInt32?, fields : Array(Storage), mutable : Array(Bool)

  @list_of_types = [] of Binary
  @layouts = {} of UInt32 => Layout
  @void_signatures = {} of UInt32 => Bool
  @list_of_imports = [] of Binary
  @list_of_functions = [] of PendingFunction
  @list_of_tags = [] of Binary
  @list_of_globals = [] of Binary
  @exports = {} of String => UInt32
  @set_of_declarations = Set(UInt32).new
  @list_of_segments = [] of Binary
  @list_of_names = [] of String
  @has_byte_array = false
  @start : UInt32?

  # Returns the type index of a mutable array of *element*. Reserves type
  # zero for the host byte array when used. Raises `ArgumentError` for an
  # invalid storage code or an unavailable host byte reference.
  def add_array(element : Storage) : UInt32
    entry = Binary.new
    entry.byte(0x5e)
    field(entry, element)
    @has_byte_array = element == 0x78 if @list_of_types.empty?
    register(entry)
  end

  # Reserves a recursion-group member and returns its type index.
  def reserve_type : UInt32
    register(Binary.new)
  end

  # Returns the type index of a struct in the reserved *slot* or a new one.
  # Snapshots *fields*, including the parent prefix. Raises `ArgumentError`
  # for an unknown parent or an incompatible prefix.
  def add_struct(parent : UInt32?, fields : Vector, mutable : Bool = true, slot : UInt32? = nil) : UInt32
    if parent
      prefix = @layouts[parent]? || raise ArgumentError.new("Unknown WasmGC parent")
      prefix.fields.each_with_index(0_u32) do |field_type, index|
        unless fields[index]? == field_type
          raise ArgumentError.new("WasmGC subtype changes inherited field #{index}")
        end
      end
    end
    index = slot || reserve_type
    @layouts[index] = Layout.new(parent, fields.dup, Array(Bool).new(fields.size, mutable))
    index
  end

  # Marks the zero-based field *position* of type *index* mutable in its
  # declaring layout. Raises `KeyError` for an unknown layout or
  # `IndexError` for a missing field.
  def mark_mutable(index : UInt32, position : UInt32) : Nil
    declaring_layout(index, position).mutable[position] = true
  end

  private def declaring_layout(index : UInt32, position : UInt32) : Layout
    layout = @layouts[index]
    if (parent = layout.parent) && position < @layouts[parent].fields.size
      return declaring_layout(parent, position)
    end
    layout
  end

  private def emit_struct(entry : Binary, index : UInt32, layout : Layout) : Nil
    entry.byte(0x50)
    if parent = layout.parent
      entry.byte(1)
      entry.unsigned(parent)
    else
      entry.byte(0)
    end
    entry.byte(0x5f)
    entry.unsigned(layout.fields.size.to_u32)
    layout.fields.each_with_index(0_u32) do |storage, position|
      field(entry, storage, declaring_layout(index, position).mutable[position])
    end
  end

  # Returns the type index for the parameter and result lists. Raises
  # `ArgumentError` for invalid value types or a host reference (0x64)
  # without a byte array at type index zero.
  def add_signature(params : Vector, results : Vector) : UInt32
    entry = Binary.new
    entry.byte(0x60)
    types(entry, params)
    types(entry, results)
    index = register(entry)
    @void_signatures[index] = results.empty?
    index
  end

  # Returns the function index of an import with the given signature index.
  # Raises `ArgumentError` for an unknown signature or a late import.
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

  # Returns the new function index and retains *locals* and *body* until
  # encoding. Raises `ArgumentError` for an unknown signature index.
  def add_function(function_name : String, signature : UInt32, locals : Vector, body : Binary) : UInt32
    check_signature(signature)
    index = @list_of_names.size.to_u32
    @list_of_functions << {signature, locals, body}
    @list_of_names << function_name
    index
  end

  # Exports the function at *index* under a UTF-8 name. Raises
  # `ArgumentError` for an unknown function or a duplicate export name.
  def add_export(export_name : String, index : UInt32) : Nil
    check_function(index)
    raise ArgumentError.new("Duplicate WasmGC export #{export_name}") if @exports.has_key?(export_name)
    @exports[export_name] = index
  end

  # Returns the tag index for a payload signature. Raises `ArgumentError`
  # if the signature index is unknown or the signature has results.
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

  # Registers the function at *index* to run once per instance. Raises
  # `ArgumentError` for an unknown function index.
  def start=(index : UInt32) : Nil
    check_function(index)
    @start = index
  end

  # Returns the global index for a constant initializer without its final end.
  # Raises `ArgumentError` for an empty initializer or an invalid value type.
  def add_global(value_type : Storage, initializer : Binary, mutable : Bool = true) : UInt32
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

  # Makes a function index available to `ref.func` in first-declaration
  # order. Raises `ArgumentError` for an unknown function index.
  def declare_function(index : UInt32) : Nil
    check_function(index)
    @set_of_declarations << index
  end

  # Copies *payload* into a passive segment and returns its data segment index.
  def add_data(payload : Bytes) : UInt32
    entry = Binary.new
    entry.byte(1)
    entry.vector(payload)
    index = @list_of_segments.size.to_u32
    @list_of_segments << entry
    index
  end

  # Returns the module bytes in WebAssembly section order. Raises
  # `ArgumentError` for an invalid field or local storage type.
  def encode : Bytes
    output = Binary.new
    output.raw(Bytes[0, 0x61, 0x73, 0x6d, 1, 0, 0, 0])
    unless @list_of_types.empty?
      output.section(1) do |group|
        group.byte(1)
        group.byte(0x4e)
        group.unsigned(@list_of_types.size.to_u32)
        @list_of_types.each_with_index(0_u32) do |entry, index|
          if layout = @layouts[index]?
            emit_struct(group, index, layout)
          else
            group.raw(entry.bytes)
          end
        end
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
    if start = @start
      output.section(8) { |section| section.unsigned(start) }
    end
    unless @set_of_declarations.empty?
      output.section(9) do |elements|
        elements.raw(Bytes[1, 3, 0]) # one declarative segment of function indices
        elements.unsigned(@set_of_declarations.size.to_u32)
        @set_of_declarations.each { |index| elements.unsigned(index) }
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
          @list_of_names.each_with_index(0_u32) do |function_name, index|
            names.unsigned(index)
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

  private def field(entry : Binary, field_type : Storage, mutable : Bool = true) : Nil
    if field_type.is_a?(UInt8) && (field_type == 0x78 || field_type == 0x77)
      entry.byte(field_type)
    else
      value(entry, field_type)
    end
    entry.byte(mutable ? 1_u8 : 0_u8)
  end

  private def types(entry : Binary, list_of_types : Vector) : Nil
    entry.unsigned(list_of_types.size.to_u32)
    list_of_types.each { |value_type| value(entry, value_type) }
  end

  private def value(entry : Binary, value_type : Storage) : Nil
    return entry.heap_type(value_type) if value_type.is_a?(HeapRef)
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
