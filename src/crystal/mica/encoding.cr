require "./version"

# Character-set conversion in Crystal, to the WHATWG Encoding Standard
# (https://encoding.spec.whatwg.org/), with no iconv.
#
# Every encoding of the standard decodes to UTF-8 and (except
# replacement) encodes from it, streaming, with three error modes; a
# second label rule keeps iconv's meanings for the names Crystal programs
# pass to `String#encode`. See docs/encoding.md.
#
# ```
# codec = Mica::Encoding.lookup!("shift_jis")
# Mica::Encoding.decode(Bytes[0x82, 0xA0], codec) # => "あ"
# Mica::Encoding.encode("あ", codec)               # => Bytes[0x82, 0xA0]
# Mica::Encoding.decode(Bytes[0x82], codec)       # => "�"
# ```
module Crystal::Mica::Encoding
  # Decodes *bytes* from *codec* into a String.
  #
  # Raises `ConversionError` for a problem in `ErrorMode::Fatal`.
  def self.decode(bytes : Bytes, codec : Codec, error_mode : ErrorMode = ErrorMode::Replacement, strip_bom : Bool = false) : String
    codec.decoder(error_mode, strip_bom).decode(bytes)
  end

  # Encodes *text* into *codec*.
  #
  # Raises `ConversionError` for a problem in `ErrorMode::Fatal` (the
  # default: a character the encoding lacks, or invalid UTF-8 in *text*).
  def self.encode(text : String | Bytes, codec : Codec, error_mode : ErrorMode = ErrorMode::Fatal) : Bytes
    codec.encoder(error_mode).encode(text.to_slice)
  end

  # Returns the encoding a byte order mark at the start of *bytes* names
  # and the mark's length, or nil (the Encoding Standard's "BOM sniff":
  # UTF-8, UTF-16BE, UTF-16LE).
  def self.sniff_byte_order_mark(bytes : Bytes) : {Codec, Int32}?
    if bytes.size >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF
      {Codec::UTF8, 3}
    elsif bytes.size >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF
      {Codec::UTF16BE, 2}
    elsif bytes.size >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE
      {Codec::UTF16LE, 2}
    end
  end
end

require "./core/position"
require "./core/error"
require "./encoding/codec"
require "./encoding/result"
require "./encoding/tables"
require "./encoding/labels"
require "./encoding/decoder"
require "./encoding/decoders/unicode"
require "./encoding/decoders/legacy"
require "./encoding/encoder"
