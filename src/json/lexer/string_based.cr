# crystal: strict
require "strict"

# :nodoc:
class JSON::Lexer::StringBased < JSON::Lexer
  def initialize(string : String | Bytes)
    super()
    @reader = Char::Reader.new(string)
    @number_start = 0
  end

  # Consumes a string by remembering the start position of it and then
  # doing a substring of the original string.
  # If we find an escape sequence (\) we can't do that anymore so we
  # go through a slow path where we accumulate everything in a buffer
  # to build the resulting string.
  @[Override]
  private def consume_string : String
    start_pos = current_pos

    while true
      case next_char
      when '\0'
        raise "Unterminated string"
      when '\\'
        return consume_string_slow_path start_pos
      when '"'
        next_char
        break
      else
        if 0 <= current_char.ord < 32
          unexpected_char
        end
      end
    end

    start_pos += 1
    end_pos = current_pos - 1
    if @expects_object_key
      @token.string_value = @string_pool.get(slice_range(start_pos, end_pos))
    else
      @token.string_value = string_range(start_pos, end_pos)
    end
  end

  private def consume_string_slow_path(start_pos : Int32) : String
    consume_string_with_buffer do
      @buffer.write slice_range(start_pos + 1, current_pos)
      @buffer << consume_string_escape_sequence
    end
  end

  private def current_pos : Int32
    @reader.pos
  end

  def string_range(start_pos : Int, end_pos : Int) : String
    if string = @reader.string?
      string.byte_slice(start_pos, end_pos - start_pos)
    else
      String.new(slice_range(start_pos, end_pos))
    end
  end

  def slice_range(start_pos : Int, end_pos : Int) : Bytes
    # Both reader constructors keep the input slice, even when there is no String.
    @reader.@slice[start_pos, end_pos - start_pos]
  end

  @[Override]
  private def next_char_no_column_increment : Char
    char = @reader.next_char
    if char == '\0' && @reader.has_next?
      unexpected_char
    end
    char
  end

  @[Override]
  private def current_char : Char
    @reader.current_char
  end

  @[Override]
  private def number_start : Int32
    @number_start = current_pos
  end

  @[Override]
  private def append_number_char : Nil
    # Nothing
  end

  @[Override]
  private def number_string : String
    string_range(@number_start, current_pos)
  end
end
