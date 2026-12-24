require "base64"
require "crypto/subtle"
require "./error"

module Crystal::Beryl::Encoding
  # Reads PEM, the textual encoding of RFC 7468: blocks of base64 between
  # `-----BEGIN LABEL-----` and `-----END LABEL-----` lines.
  #
  # The reader takes the strict form of RFC 7468 §3 with the leniencies
  # its §5.2 allows: text outside the blocks is ignored (so a file can carry
  # comments or `openssl x509 -text` output), lines may end in LF or CRLF,
  # and base64 lines may be of any length. Inside a block only base64
  # characters and whitespace may appear, and the END label must match the
  # BEGIN label.
  #
  # ```
  # Crystal::Beryl::Encoding::PEM.decode(File.read("chain.pem"), label: "CERTIFICATE") # => Array(Bytes)
  # ```
  module PrivacyEnhancedMail
    # One block: its label and the bytes it holds.
    record Block, label : String, bytes : Bytes

    # The default PEM text limit is 4 MiB. The Mozilla root set is about
    # 250 KB and a certificate chain is usually a few KB.
    LARGEST_TEXT_BYTESIZE = 4 * 1024 * 1024

    # The largest Base64 body one block may hold, 715,827,880 bytes: the last
    # whole quartet whose decoded size times 4 fits in Int32. `Base64.decode`
    # multiplies the input length by 3 and `strict_encode` the decoded length
    # by 4, both in Int32, so a longer body would overflow there. Raising the
    # text limit still leaves this per-block cap.
    LARGEST_BASE64_BYTESIZE = (Int32::MAX // 3 // 4 * 4).to_u32

    # :nodoc:
    # Checks a growing body before the next line is appended: *bytesize* is
    # the body's length with that line. Raises `LimitExceeded` past
    # `LARGEST_BASE64_BYTESIZE`.
    def self.check_base64_size(bytesize : UInt32) : Nil
      if bytesize > LARGEST_BASE64_BYTESIZE
        raise LimitExceeded.new("a base64 body exceeds #{LARGEST_BASE64_BYTESIZE} bytes")
      end
    end

    # Returns every block in *text*, in order. Raises `MalformedEncoding`
    # for a malformed block and `LimitExceeded` when the text exceeds
    # *largest_text_bytesize* or a body exceeds `LARGEST_BASE64_BYTESIZE`.
    def self.decode_blocks(text : String, *, largest_text_bytesize : Int32 = LARGEST_TEXT_BYTESIZE) : Array(Block)
      if text.bytesize > largest_text_bytesize
        raise LimitExceeded.new("the PEM text has #{text.bytesize} bytes; the limit is #{largest_text_bytesize}")
      end

      list_of_blocks = [] of Block
      open_label : String? = nil
      body = String::Builder.new
      text.each_line(chomp: true).with_index do |line, line_index|
        line = line.rstrip(" \t\r")
        if label = open_label
          if line.starts_with?("-----END ")
            end_label = encapsulation_label(line, "-----END ", line_index)
            unless end_label == label
              raise MalformedEncoding.new("the END label differs from the BEGIN label (line #{line_index + 1})")
            end
            list_of_blocks << Block.new(label, decode_base64(body.to_s, line_index))
            open_label = nil
            body = String::Builder.new
          else
            # Disjoint parts of the same text, so the sum fits its Int32 size.
            check_base64_size((body.bytesize + line.bytesize).to_u32)
            body << line
          end
        elsif line.starts_with?("-----BEGIN ")
          open_label = encapsulation_label(line, "-----BEGIN ", line_index)
        end
      end
      # A label can span nearly the entire input. Keep it out of diagnostics.
      raise MalformedEncoding.new("a PEM block is never closed") if open_label
      list_of_blocks
    end

    # Returns the bytes of every block labeled *label* in *text*, ignoring
    # blocks with other labels.
    def self.decode(text : String, *, label : String) : Array(Bytes)
      decode_blocks(text).select { |block| block.label == label }.map(&.bytes)
    end

    # Returns *bytes* as one PEM block labeled *label*, with 64-character
    # lines (RFC 7468 §2).
    def self.encode(bytes : Bytes, *, label : String) : String
      String.build do |io|
        io << "-----BEGIN " << label << "-----\n"
        Base64.strict_encode(bytes).each_char.each_slice(64) do |list_of_characters|
          list_of_characters.each { |character| io << character }
          io << '\n'
        end
        io << "-----END " << label << "-----\n"
      end
    end

    private def self.encapsulation_label(line : String, prefix : String, line_index : Int32) : String
      unless line.ends_with?("-----") && line.size >= prefix.size + 5
        raise MalformedEncoding.new("a malformed encapsulation boundary (line #{line_index + 1})")
      end
      label = line[prefix.size, line.size - prefix.size - 5]
      # RFC 7468 §3: labels are printable ASCII other than '-', with single
      # spaces or hyphens between words.
      unless label.each_char.all? { |character| character.ascii_alphanumeric? || character == ' ' || character == '-' || character == '#' }
        raise MalformedEncoding.new("a label with characters RFC 7468 does not allow (line #{line_index + 1})")
      end
      label
    end

    private def self.valid_base64_padding?(compact : String) : Bool
      return false if compact.bytesize % 4 != 0
      first = compact.index('=')
      return true unless first
      first == compact.bytesize - 1 || (first == compact.bytesize - 2 && compact.ends_with?("=="))
    end

    private def self.decode_base64(body : String, line_index : Int32) : Bytes
      # Reject binary input before a character-based deletion can expand
      # invalid UTF-8 into replacement characters. Most bodies need no copy.
      unless body.ascii_only?
        raise MalformedEncoding.new("a block holds a non-ASCII base64 byte (before line #{line_index + 1})")
      end
      compact = body.includes?(' ') || body.includes?('\t') ? body.delete(" \t") : body
      unless compact.each_char.all? { |character| character.ascii_alphanumeric? || character == '+' || character == '/' || character == '=' }
        raise MalformedEncoding.new("a block holds a character that is not base64 (before line #{line_index + 1})")
      end
      unless valid_base64_padding?(compact)
        raise MalformedEncoding.new("a block's base64 is not padded to whole groups (before line #{line_index + 1})")
      end
      decoded = Base64.decode(compact)
      # Base64 has one canonical encoding of any bytes; refuse the others
      # (padding bits set), so the bytes of a block decide its text.
      unless ::Crypto::Subtle.constant_time_compare(Base64.strict_encode(decoded), compact)
        raise MalformedEncoding.new("a block's base64 is not in its canonical form (before line #{line_index + 1})")
      end
      decoded
    rescue Base64::Error
      raise MalformedEncoding.new("a block holds invalid base64 (before line #{line_index + 1})")
    end
  end

  alias PEM = PrivacyEnhancedMail
end
