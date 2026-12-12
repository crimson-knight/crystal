# crystal: strict

# :nodoc:
class JSON::Lexer::IOBased < JSON::Lexer
  def initialize(@io : IO)
    super()
    @current_char = @io.read_char || '\0'
  end

  private getter current_char : Char

  @[Override]
  private def next_char_no_column_increment : Char
    char = @io.read_char
    if char == '\0'
      unexpected_char
    end
    @current_char = char || '\0'
  end

  @[Override]
  private def consume_string : String
    consume_string_with_buffer
  end

  @[Override]
  private def number_start : Nil
    @buffer.clear
  end

  @[Override]
  private def append_number_char : Nil
    @buffer << current_char
  end

  @[Override]
  private def number_string : String
    @buffer.to_s
  end
end
