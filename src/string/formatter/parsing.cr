# crystal: strict

struct String::Formatter(A)
  def initialize(string : String | Bytes, @args : A, @io : IO)
    @reader = Char::Reader.new(string)
    @arg_index = 0
  end

  def format : Nil
    while @reader.has_next?
      case char = current_char
      when '%'
        consume_percent
      else
        @io << char
      end
      next_char
    end
  end

  private def consume_percent : Nil
    case next_char
    when '{'
      next_char
      consume_substitution
    when '<'
      next_char
      consume_formatted_substitution
    when '%'
      @io << '%'
    else
      flags = consume_flags
      consume_type flags, nil
    end
  end

  private def consume_substitution : Nil
    key = consume_substitution_key '}'
    # note: "`@io << (arg_at(key))` has no type" without this `arg` variable
    arg = arg_at(key)
    @io << arg
  end

  private def consume_formatted_substitution : Nil
    key = consume_substitution_key '>'
    args_are :named
    next_char
    flags = consume_flags
    consume_type flags, key
  end

  private def consume_substitution_key(end_char : Char) : String
    String.build do |io|
      loop do
        unless @reader.has_next?
          raise ArgumentError.new "Malformed name - unmatched parenthesis"
        end

        case current_char
        when end_char
          break
        else
          io << current_char
        end
        next_char
      end
    end
  end

  private def consume_flags : Flags
    flags = consume_format_flags_and_width
    flags = consume_precision(flags)
    flags
  end

  private def consume_format_flags_and_width : Flags
    flags = Flags.new

    while true
      case current_char
      when ' '
        flags.space = true
      when '#'
        flags.sharp = true
      when '+'
        flags.plus = true
      when '-'
        flags.minus = true
      when '0'
        flags.zero = true
      when '1'..'9'
        val, size = consume_number
        if current_char == '$'
          args_are :numbered
          raise ArgumentError.new("Cannot specify parameter number more than once") if flags.index
          flags.index = val
          next_char
          next
        else
          flags.width = val
          {% unless HAS_RYU_PRINTF %}
            flags.width_size = size
          {% end %}
          break
        end
      when '*'
        val = consume_dynamic_value
        flags.width = val
        {% unless HAS_RYU_PRINTF %}
          flags.width_size = val.to_s.size
        {% end %}
        break
      else
        break
      end
      next_char
    end

    flags
  end

  private def consume_precision(flags : Flags) : Flags
    if current_char == '.'
      case next_char
      when '0'..'9'
        num, size = consume_number
        flags.precision = num
        {% unless HAS_RYU_PRINTF %}
          flags.precision_size = size
        {% end %}
      when '*'
        val = consume_dynamic_value
        if val >= 0
          flags.precision = val
          {% unless HAS_RYU_PRINTF %}
            flags.precision_size = val.to_s.size
          {% end %}
        end
      else
        flags.precision = 0
        {% unless HAS_RYU_PRINTF %}
          flags.precision_size = 1
        {% end %}
      end
    end
    flags
  end

  private def consume_dynamic_value : Int32
    next_char
    if current_char.in?('0'..'9')
      index, _ = consume_number
      unless current_char == '$'
        raise ArgumentError.new("Expected '$' after dynamic value '*' with parameter number")
      end
      next_char
    end

    value = arg_at(index)
    if value.is_a?(Int)
      value.to_i
    else
      raise ArgumentError.new("Expected dynamic value '*' to be an Int - #{value.inspect} (#{value.class.inspect})")
    end
  end

  private def consume_number : {Int32, Int32}
    num = current_char - '0'
    size = 1
    next_char
    while true
      case char = current_char
      when '0'..'9'
        num *= 10
        num += char - '0'
        size += 1
      else
        break
      end
      next_char
    end
    {num, size}
  end

  private def consume_type(flags : Flags, index : String?) : Nil
    # if coming from `%<foo>...`, then we already have `@arg_mode.named?`, so
    # supplying numbered parameters will raise
    arg = arg_at(flags.index || index)

    case char = current_char
    when 'c'
      char flags, arg
    when 's'
      string flags, arg
    when 'b'
      flags.base = 2
      flags.type = char
      int flags, arg
    when 'o'
      flags.base = 8
      flags.type = char
      int flags, arg
    when 'd', 'i'
      flags.base = 10
      int flags, arg
    when 'x', 'X'
      flags.base = 16
      flags.type = char
      int flags, arg
    when 'a', 'A', 'e', 'E', 'f', 'g', 'G'
      flags.type = char
      flags.float = true
      float flags, arg
    else
      raise ArgumentError.new("Malformed format string - %#{char.inspect}")
    end
  end

  def int(flags : Flags, arg : Int) : Nil
    precision = int_precision(arg, flags)
    base_str = arg.to_s(flags.base, precision: precision, upcase: flags.uppercase?)
    str_size = base_str.bytesize
    str_size += 1 if arg >= 0 && (flags.plus || flags.space)
    str_size += 2 if flags.sharp && flags.base != 10 && arg != 0

    # If `arg` is zero-padded, we let the precision argument do the right-justification
    pad(str_size, flags) if flags.left_padding? && flags.padding_char != '0'

    write_plus_or_space(arg, flags)

    if flags.sharp && arg < 0
      @io << '-'
      write_base_prefix(flags)
      @io.write_string base_str.unsafe_byte_slice(1)
    else
      write_base_prefix(flags) if flags.sharp && arg != 0
      @io << base_str
    end

    pad(str_size, flags) if flags.right_padding?
  end

  private def write_base_prefix(flags : Flags) : Nil
    case flags.base
    when 2, 8, 16
      @io << '0' << flags.type
    end
  end

  private def int_precision(int : Int, flags : Flags) : Int32
    if precision = flags.precision
      precision
    elsif flags.left_padding? && flags.padding_char == '0'
      width = flags.width
      width -= 1 if int < 0 || flags.plus || flags.space
      {width, 1}.max
    else
      1
    end
  end

  def pad(consumed : Int, flags : Flags) : Nil
    padding_char = flags.padding_char
    (flags.width.abs - consumed).times do
      @io << padding_char
    end
  end

  def pad_int(int : Int, flags : Flags) : Nil
    size = int.to_s(flags.base).bytesize
    size += 1 if int >= 0 && (flags.plus || flags.space)
    pad size, flags
  end

  private def args_are(mode : Mode) : Nil
    if @arg_mode.none?
      @arg_mode = mode
    elsif mode != @arg_mode
      raise ArgumentError.new "Cannot mix #{@arg_mode.to_s.downcase} parameters with #{mode.to_s.downcase} ones"
    end
  end

  private def current_char : Char
    @reader.current_char
  end

  private def next_char : Char
    @reader.next_char
  end
end
