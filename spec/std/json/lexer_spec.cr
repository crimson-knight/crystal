require "spec"
require "json"

private def it_lexes(string, expected_kind : JSON::Token::Kind, expected_to_s = string, file = __FILE__, line = __LINE__)
  it "lexes #{string} from string", file, line do
    lexer = JSON::Lexer.new string
    token = lexer.next_token
    token.kind.should eq(expected_kind)
    token.to_s.should eq(expected_to_s)
  end

  it "lexes #{string} from IO", file, line do
    lexer = JSON::Lexer.new IO::Memory.new(string)
    token = lexer.next_token
    token.kind.should eq(expected_kind)
    token.to_s.should eq(expected_to_s)
  end
end

private def it_lexes_string(string, string_value, file = __FILE__, line = __LINE__)
  it "lexes #{string} from String", file, line do
    lexer = JSON::Lexer.new string
    token = lexer.next_token
    token.kind.should eq(JSON::Token::Kind::String)
    token.string_value.should eq(string_value)
    token.to_s.should eq(token.string_value)
  end

  it "lexes #{string} from IO", file, line do
    lexer = JSON::Lexer.new IO::Memory.new(string)
    token = lexer.next_token
    token.kind.should eq(JSON::Token::Kind::String)
    token.string_value.should eq(string_value)
    token.to_s.should eq(token.string_value)
  end
end

private def it_lexes_int(string, int_value, file = __FILE__, line = __LINE__)
  it "lexes #{string} from String", file, line do
    lexer = JSON::Lexer.new string
    token = lexer.next_token
    token.kind.should eq(JSON::Token::Kind::Int)
    token.int_value.should eq(int_value)
    token.raw_value.should eq(string)
    token.to_s.should eq(token.raw_value)
  end

  it "lexes #{string} from IO", file, line do
    lexer = JSON::Lexer.new IO::Memory.new(string)
    token = lexer.next_token
    token.kind.should eq(JSON::Token::Kind::Int)
    token.int_value.should eq(int_value)
    token.raw_value.should eq(string)
    token.to_s.should eq(token.raw_value)
  end
end

private def it_lexes_float(string, float_value, file = __FILE__, line = __LINE__)
  it "lexes #{string} from String", file, line do
    lexer = JSON::Lexer.new string
    token = lexer.next_token
    token.kind.should eq(JSON::Token::Kind::Float)
    token.float_value.should eq(float_value)
    token.raw_value.should eq(string)
    token.to_s.should eq(token.raw_value)
  end

  it "lexes #{string} from IO", file, line do
    lexer = JSON::Lexer.new IO::Memory.new(string)
    token = lexer.next_token
    token.kind.should eq(JSON::Token::Kind::Float)
    token.float_value.should eq(float_value)
    token.raw_value.should eq(string)
    token.to_s.should eq(token.raw_value)
  end
end

private def it_errors_to_lex(string, message, *, io_message = message, file = __FILE__, line = __LINE__)
  it "errors if lexing #{string} from String", file: file, line: line do
    error = expect_raises(JSON::ParseException) { JSON::Lexer.new(string).next_token }
    error.class.should eq(JSON::ParseException)
    error.message.should eq(message)
  end

  it "errors if lexing #{string} from IO", file: file, line: line do
    error = expect_raises(JSON::ParseException) { JSON::Lexer.new(IO::Memory.new(string)).next_token }
    error.class.should eq(JSON::ParseException)
    error.message.should eq(io_message)
  end
end

private def it_lexes_at_eof(string : String, expected_kind : JSON::Token::Kind, expected_value = string, file = __FILE__, line = __LINE__)
  {string, string.to_slice}.each do |input|
    it "reads #{string} at EOF from #{input.class}", file, line do
      lexer = JSON::Lexer::StringBased.new(input)
      token = lexer.next_token
      token.kind.should eq(expected_kind)
      token.to_s.should eq(expected_value)
      lexer.next_token.kind.should eq(JSON::Token::Kind::EOF)
    end
  end
end

describe JSON::Lexer do
  it_lexes_at_eof "true", :true
  it_lexes_at_eof "false", :false
  it_lexes_at_eof "null", :null
  it_lexes_at_eof "-12.3e4", :float
  it_lexes_at_eof %("café"), :string, "café"
  it_lexes_at_eof %("a\\nb"), :string, "a\nb"

  it "reads a delimited literal from a byte-backed reader" do
    lexer = JSON::Lexer::StringBased.new("true ".to_slice)
    lexer.next_token.kind.should eq(JSON::Token::Kind::True)
    lexer.next_token.kind.should eq(JSON::Token::Kind::EOF)
  end

  it "returns EOF for empty bytes" do
    JSON::Lexer::StringBased.new("".to_slice).next_token.kind.should eq(JSON::Token::Kind::EOF)
  end

  it "reads a number up to the slice boundary" do
    lexer = JSON::Lexer::StringBased.new("[1234]".to_slice[1, 3])
    token = lexer.next_token
    token.kind.should eq(JSON::Token::Kind::Int)
    token.raw_value.should eq("123")
    lexer.next_token.kind.should eq(JSON::Token::Kind::EOF)
  end

  it "pools repeated object keys from bytes" do
    lexer = JSON::Lexer::StringBased.new(%("é" "é").to_slice)
    key = lexer.next_token_expect_object_key.string_value
    key.should eq("é")
    lexer.next_token_expect_object_key.string_value.should be(key)
    lexer.next_token.kind.should eq(JSON::Token::Kind::EOF)
  end

  it "pools empty, escaped, and multibyte keys up to the closing quote at EOF" do
    input = %( "" "é" "\\u00e9" "é")
    {input, "a#{input}b".to_slice[1, input.bytesize]}.each do |source|
      lexer = JSON::Lexer::StringBased.new(source)
      lexer.next_token_expect_object_key.string_value.should eq("")
      key = lexer.next_token_expect_object_key.string_value
      key.should eq("é")
      lexer.next_token_expect_object_key.string_value.should be(key)
      lexer.next_token_expect_object_key.string_value.should be(key)
      lexer.next_token.kind.should eq(JSON::Token::Kind::EOF)
    end
  end

  it "requires the closing quote in the input slice before pooling a key" do
    bytes = %("é").to_slice
    { {1, 2}, {bytes.size - 1, 3} }.each do |length, column|
      lexer = JSON::Lexer::StringBased.new(bytes[0, length])
      error = expect_raises(JSON::ParseException) { lexer.next_token_expect_object_key }
      error.message.should eq("Unterminated string at line 1, column #{column}")
    end
  end

  it "counts a plain prefix once before a quote, a multibyte character, or an escape" do
    {"", " ", "!\x7F", "abc", "prefix" * 32}.each do |prefix|
      { {"", ""}, {"é", "é"}, {"\\t", "\t"}, {"\\\"", "\""}, {"\\u00e9", "é"} }.each do |suffix, decoded|
        text = %("#{prefix}#{suffix}",1)
        {text, "x#{text}y".to_slice[1, text.bytesize]}.each do |input|
          lexer = JSON::Lexer::StringBased.new(input)
          lexer.next_token_expect_object_key.string_value.should eq(prefix + decoded)
          comma = lexer.next_token
          comma.kind.should eq(JSON::Token::Kind::Comma)
          comma.column_number.should eq(prefix.size + suffix.size + 3)
        end
      end
    end
  end

  it "reports the first control byte or missing closing quote after plain text" do
    {"\x1f", "\0", ""}.each do |ending|
      text = %("abc#{ending})
      {text, "x#{text}\"".to_slice[1, text.bytesize]}.each do |input|
        lexer = JSON::Lexer::StringBased.new(input)
        error = expect_raises(JSON::ParseException) { lexer.next_token }
        error.line_number.should eq(1)
        error.column_number.should eq(5)
      end
    end
  end

  it "rejects a truncated literal at the end of a byte slice" do
    lexer = JSON::Lexer::StringBased.new("true".to_slice[0, 3])
    error = expect_raises(JSON::ParseException) { lexer.next_token }
    error.message.should eq("Unexpected char '\0' at line 1, column 4")
  end

  it "rejects a NUL byte immediately before EOF" do
    lexer = JSON::Lexer::StringBased.new("2\0".to_slice)
    error = expect_raises(JSON::ParseException) { lexer.next_token }
    error.message.should eq("Unexpected char '\0' at line 1, column 2")
  end

  it_lexes_string "\" \"", " "
  it_errors_to_lex "\"\u001f\"", "Unexpected char '\u001f' at line 1, column 2"
  it_errors_to_lex "\" ", "Unterminated string at line 1, column 3"
  it_lexes "", :EOF, expected_to_s: "<EOF>"
  it_lexes "{", :begin_object
  it_lexes "}", :end_object
  it_lexes "[", :begin_array
  it_lexes "]", :end_array
  it_lexes ",", :comma
  it_lexes ":", :colon
  it_lexes " \n\t\r :", :colon, expected_to_s: ":"
  it_lexes "true", :true
  it_lexes "false", :false
  it_lexes "null", :null
  it_lexes_string "\"hello\"", "hello"
  it_lexes_string "\"hello\\\"world\"", "hello\"world"
  it_lexes_string "\"hello\\\\world\"", "hello\\world"
  it_lexes_string "\"hello\\/world\"", "hello/world"
  it_lexes_string "\"hello\\bworld\"", "hello\bworld"
  it_lexes_string "\"hello\\fworld\"", "hello\fworld"
  it_lexes_string "\"hello\\nworld\"", "hello\nworld"
  it_lexes_string "\"hello\\rworld\"", "hello\rworld"
  it_lexes_string "\"hello\\tworld\"", "hello\tworld"
  it_lexes_string "\"\\u201chello world\\u201d\"", "“hello world”"
  it_lexes_string "\"\\uD800\\uDC00\"", 0x10000.unsafe_chr.to_s
  it_lexes_string "\"\\uD840\\uDC00\"", 0x20000.unsafe_chr.to_s
  it_lexes_string "\"\\uDBFF\\uDFFF\"", 0x10ffff.unsafe_chr.to_s
  it_lexes_string "\"\\uD834\\uDD1E\"", "𝄞"
  it_errors_to_lex %("\\uD800"), "Unterminated UTF-16 sequence at line 1, column 8"
  it_errors_to_lex %("\\uDC00"), "Invalid UTF-16 sequence at line 1, column 7"
  it_errors_to_lex %("\\uD800\\u0020"), "Invalid UTF-16 sequence at line 1, column 13"
  # The IO reader detects NUL before updating its current character.
  it_errors_to_lex "2\x003", "Unexpected char '\0' at line 1, column 2",
    io_message: "Unexpected char '2' at line 1, column 2"
  it_lexes_int "0", 0
  it_lexes_int "1", 1
  it_lexes_int "1234", 1234
  it_lexes_float "0.123", 0.123
  it_lexes_float "1234.567", 1234.567
  it_lexes_float "0e1", 0
  it_lexes_float "0E1", 0
  it_lexes_float "0.1e1", 0.1e1
  it_lexes_float "0e+12", 0
  it_lexes_float "0e-12", 0
  it_lexes_float "1e2", 1e2
  it_lexes_float "1E2", 1e2
  it_lexes_float "1e+12", 1e12
  it_lexes_float "1.2e-3", 1.2e-3
  it_lexes_float "9.91343313498688", 9.91343313498688
  it_lexes_int "-1", -1
  it_lexes_float "-1.23", -1.23
  it_lexes_float "-1.23e4", -1.23e4
  it_lexes_float "-1.23e4", -1.23e4
  it_lexes_float "1000000000000000000.0", 1000000000000000000.0
  it_lexes_float "6000000000000000000.0", 6000000000000000000.0
  it_lexes_float "9000000000000000000.0", 9000000000000000000.0
  it_lexes_float "9876543212345678987654321.0", 9876543212345678987654321.0
  it_lexes_float "9876543212345678987654321e20", 9876543212345678987654321e20
  it_lexes_float "10.100000000000000000000", 10.1
end
