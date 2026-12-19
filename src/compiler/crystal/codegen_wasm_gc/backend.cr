# crystal: strict

module Crystal::WasmGC
end

require "./binary"

# Lowers the typed program and publishes a module only after validation.
class Crystal::WasmGC::Backend
  @list_of_lines = [] of String

  # Compiles the cleaned AST using the same semantic types as the native driver.
  def self.build(program : Program, node : ASTNode, output_filename : String) : Nil
    backend = new(program)
    backend.lower(node)
    binary = backend.encode
    validate(binary)
    File.write(output_filename, binary)
  end

  # Validates the entire binary including every function body.
  private def self.validate(binary : Bytes) : Nil
    errors = IO::Memory.new
    options = ["-", "--enable-gc", "--enable-reference-types", "--enable-multivalue",
               "--enable-bulk-memory", "--enable-exception-handling", "-q", "-o", "/dev/null"]
    status = Process.run("wasm-opt", options, input: IO::Memory.new(binary), error: errors)
    raise CompilerError.new("wasm32-gc validation failed: #{errors}") unless status.success?
  rescue ex : File::NotFoundError
    raise CompilerError.new("wasm32-gc requires wasm-opt on PATH (scripts/wasm32-tools.sh --gc)")
  end

  def initialize(@program : Program)
  end

  # Collects only calls resolved to this target's prelude.
  def lower(node : ASTNode) : Nil
    case node
    when Expressions
      node.expressions.each { |expression| lower(expression) }
    when FileNode
      lower(node.node)
    when Nop, Def
      # Declarations have no runtime effect.
    when Call
      argument = node.args.first?
      origin = node.target_def.location.try(&.filename)
      unless node.name == "puts" && origin.is_a?(String) && origin.ends_with?("/wasm_gc/prelude.cr") &&
             argument.is_a?(StringLiteral) && argument.type == @program.string
        node.raise "wasm32-gc expects puts with a string literal"
      end
      line = argument.value
      @list_of_lines << (line.ends_with?('\n') ? line : "#{line}\n")
    else
      node.raise "wasm32-gc cannot lower #{node.class}"
    end
  end

  # Encodes passive UTF-8 data segments and loads them as managed byte arrays.
  protected def encode : Bytes
    binary = Binary.new
    binary.raw(Bytes[0, 0x61, 0x73, 0x6d, 1, 0, 0, 0])
    binary.section(1) do |types|
      types.unsigned(5)
      types.raw(Bytes[0x5e, 0x78, 1])                         # array (mut i8)
      types.raw(Bytes[0x60, 4, 0x7f, 0x64, 0, 0x7f, 0x7f, 0]) # write
      types.raw(Bytes[0x60, 1, 0x7f, 0])                      # exit
      types.raw(Bytes[0x60, 2, 0x64, 0, 0x7f, 1, 0x7f])       # bytes_get
      types.raw(Bytes[0x60, 0, 0])                            # _start
    end
    binary.section(2) do |imports|
      imports.unsigned(2)
      imports.vector("crystal_host".to_slice)
      imports.vector("write".to_slice)
      imports.raw(Bytes[0, 1])
      imports.vector("crystal_host".to_slice)
      imports.vector("exit".to_slice)
      imports.raw(Bytes[0, 2])
    end
    binary.section(3) { |functions| functions.raw(Bytes[2, 3, 4]) }
    binary.section(7) do |exports|
      exports.unsigned(2)
      exports.vector("bytes_get".to_slice)
      exports.raw(Bytes[0, 2])
      exports.vector("_start".to_slice)
      exports.raw(Bytes[0, 3])
    end
    count = @list_of_lines.size.to_u32
    binary.section(12) { |segments| segments.unsigned(count) }
    binary.section(10) do |code|
      code.unsigned(2)
      code.vector(Bytes[0, 0x20, 0, 0x20, 1, 0xfb, 0x0d, 0, 0x0b])
      body = Binary.new
      body.unsigned(0)
      @list_of_lines.each_with_index do |line, index|
        length = line.bytesize.to_u32
        body.raw(Bytes[0x41, 1, 0x41, 0])
        body.length_constant(length)
        body.raw(Bytes[0xfb, 9, 0]) # array.new_data $bytes
        body.unsigned(index.to_u32)
        body.length_constant(0)
        body.length_constant(length)
        body.raw(Bytes[0x10, 0])
      end
      body.raw(Bytes[0x0b])
      code.vector(body.bytes)
    end
    binary.section(11) do |segments|
      segments.unsigned(count)
      @list_of_lines.each do |line|
        segments.unsigned(1)
        segments.vector(line.to_slice)
      end
    end
    binary.bytes
  end
end
