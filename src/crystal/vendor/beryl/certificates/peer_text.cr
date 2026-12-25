module Crystal::Beryl::Certificates
  # :nodoc:
  #
  # Prints text that a certificate brings, for messages and logs. Whoever
  # presents a certificate chooses that text, so it is printed on one line,
  # with a longest length, and with nothing that acts on a terminal or
  # changes the order in which the line is read.
  module PeerText
    # The most bytes printed of one name, the mark for a cut not counted.
    LARGEST_PRINTED_BYTESIZE = 512_u16

    # Characters that show nothing or only space, and those that change the
    # reading direction: Unicode's format characters, its default-ignorable
    # code points, every space but U+0020, the line and paragraph separators
    # and the empty braille pattern.
    LIST_OF_INVISIBLE_RANGES = [
      '\u{A0}'..'\u{A0}', '\u{AD}'..'\u{AD}', '\u{34F}'..'\u{34F}', '\u{600}'..'\u{605}', '\u{61C}'..'\u{61C}',
      '\u{6DD}'..'\u{6DD}', '\u{70F}'..'\u{70F}', '\u{890}'..'\u{891}', '\u{8E2}'..'\u{8E2}', '\u{115F}'..'\u{1160}',
      '\u{1680}'..'\u{1680}', '\u{17B4}'..'\u{17B5}', '\u{180B}'..'\u{180F}', '\u{2000}'..'\u{200F}', '\u{2028}'..'\u{202F}',
      '\u{205F}'..'\u{206F}', '\u{2800}'..'\u{2800}', '\u{3000}'..'\u{3000}', '\u{3164}'..'\u{3164}', '\u{FE00}'..'\u{FE0F}',
      '\u{FEFF}'..'\u{FEFF}', '\u{FFA0}'..'\u{FFA0}', '\u{FFF0}'..'\u{FFFB}', '\u{110BD}'..'\u{110BD}', '\u{110CD}'..'\u{110CD}',
      '\u{13430}'..'\u{1343F}', '\u{1BCA0}'..'\u{1BCA3}', '\u{1D173}'..'\u{1D17A}', '\u{E0000}'..'\u{E0FFF}',
    ]

    # Collects printed text up to `LARGEST_PRINTED_BYTESIZE`. A piece, such as
    # one escaped character, is printed whole or left out.
    class Line
      getter? is_cut : Bool = false

      def initialize
        @text = IO::Memory.new
      end

      def add(piece : String) : Nil
        return if @is_cut

        if @text.bytesize + piece.bytesize > LARGEST_PRINTED_BYTESIZE
          @is_cut = true
        else
          @text << piece
        end
      end

      # The text, and the mark when it was cut.
      def finish(original_bytesize : UInt32) : String
        "#{@text}#{mark(original_bytesize)}"
      end

      # The text in double quotes, and the mark after them when it was cut, so
      # no text inside the quotes can be taken for the mark.
      def finish_quoted(original_bytesize : UInt32) : String
        %("#{@text}"#{mark(original_bytesize)})
      end

      private def mark(original_bytesize : UInt32) : String
        @is_cut ? "... (cut, #{original_bytesize} bytes)" : ""
      end
    end

    # Adds the attribute value *bytes* to *line* as RFC 4514 §2.4 writes it:
    # a separator gets a backslash, and a byte that is not part of a visible
    # character is a backslash and two hexadecimal digits.
    def self.add_attribute_value(line : Line, bytes : Bytes) : Nil
      last_index = bytes.size - 1
      each_character(bytes) do |character, encoded, index|
        case character
        when nil
          line.add(escaped_bytes(encoded))
        when ',', '+', '=', '"', '\\', ';', '<', '>'
          line.add("\\#{character}")
        when '#'
          line.add(index == 0 ? "\\#" : "#")
        when ' '
          line.add(index == 0 || index == last_index ? "\\ " : " ")
        else
          line.add(visible?(character) ? character.to_s : escaped_bytes(encoded))
        end
        return if line.is_cut?
      end
    end

    # *text* in double quotes, for one name in a message.
    def self.quoted(bytes : Bytes) : String
      line = Line.new
      each_character(bytes) do |character, encoded, _|
        case character
        when nil       then line.add(escaped_bytes(encoded))
        when '"', '\\' then line.add("\\#{character}")
        else                line.add(visible?(character) ? character.to_s : escaped_bytes(encoded))
        end
        break if line.is_cut?
      end
      line.finish_quoted(bytes.size.to_u32)
    end

    # *bytes* as two hexadecimal digits each.
    def self.hexadecimal(bytes : Bytes) : String
      line = Line.new
      bytes.each do |byte|
        line.add(byte.to_s(16, precision: 2))
        break if line.is_cut?
      end
      line.finish(bytes.size.to_u32)
    end

    private def self.visible?(character : Char) : Bool
      !character.control? && LIST_OF_INVISIBLE_RANGES.none?(&.includes?(character))
    end

    private def self.escaped_bytes(bytes : Bytes) : String
      String.build { |io| bytes.each { |byte| io << '\\' << byte.to_s(16, upcase: true, precision: 2) } }
    end

    # Yields each character of *bytes*, or `nil` for bytes that are not
    # UTF-8, with its encoding and its position.
    private def self.each_character(bytes : Bytes, & : Char?, Bytes, UInt32 ->) : Nil
      reader = Char::Reader.new(String.new(bytes))
      index = 0_u32
      while index < bytes.size
        reader.pos = index.to_i32
        width = reader.current_char_width.to_u32
        yield (reader.error ? nil : reader.current_char), bytes[index, width], index
        index += width
      end
    end
  end
end
