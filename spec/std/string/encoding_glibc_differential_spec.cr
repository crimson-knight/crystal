require "../spec_helper"

# Differential of the encodings the built-in engine converts from glibc's
# tables (CP874, MACCYRILLIC, CP932) against glibc's iconv, captured once by
# `scripts/capture_glibc_encoding_fixture.cr` into
# `spec/std/data/encoding_glibc/`. Every byte, every two-byte sequence of
# CP932, and every code point is compared.
#
# It runs on the built-in engine (the default build) and, as a check of the
# fixture itself, on glibc's own iconv (`-Duse_iconv` on Linux with glibc).
# Other iconv implementations convert these names differently (macOS iconv
# reads CP874 0xDB as U+0E49 and MACCYRILLIC 0xFF as €), so the spec is
# pending there.
{% if flag?(:without_iconv) %}
  # No encoding methods in this build.
{% else %}
  private GLIBC_FIXTURES = datapath("encoding_glibc")

  # The code points *bytes* decode to as the fixture writes them
  # (`U+0041 U+0042`), or `!invalid` / `!incomplete` for iconv's errors.
  private def decoded(bytes : Bytes, name : String) : String
    String.new(bytes, name).each_char.join(' ') { |char| "U+%04X" % char.ord }
  rescue error : ArgumentError
    error.message.to_s.includes?("Incomplete") ? "!incomplete" : "!invalid"
  end

  # Reads a fixture of "key<TAB>value" lines.
  private def fixture(name : String, direction : String) : Array({String, String})
    File.read_lines(File.join(GLIBC_FIXTURES, "#{name}.#{direction}.tsv")).map do |line|
      key, value = line.split('\t', 2)
      {key, value}
    end
  end

  # glibc drops the tag characters U+E0000 to U+E007F in every conversion,
  # writing nothing for them; the built-in engine refuses them, as it does
  # for every encoding.
  private def tag_character?(code_point : Int32) : Bool
    code_point >= 0xE0000 && code_point <= 0xE007F
  end

  private def runs_against_glibc? : Bool
    {% if flag?(:use_libiconv) %}
      false
    {% elsif flag?(:use_iconv) %}
      {{ flag?(:linux) && flag?(:gnu) }}
    {% else %}
      true
    {% end %}
  end

  describe "String encodings converted from glibc's tables" do
    {
      {"CP874", 256},
      {"MACCYRILLIC", 256},
      {"CP932", 256 + 65 * 256},
    }.each do |name, sequence_count|
      it "decodes every byte#{name == "CP932" ? " and two-byte sequence" : ""} of #{name} as glibc's iconv does" do
        pending! "glibc's iconv is the reference; this build converts through another iconv" unless runs_against_glibc?
        rows = fixture(name, "decode")
        rows.size.should eq(sequence_count)
        mismatches = rows.compact_map do |key, expected|
          actual = decoded(key.hexbytes, name)
          "#{key}: glibc #{expected}, here #{actual}" unless actual == expected
        end
        mismatches.first(20).should eq([] of String)
      end

      it "encodes every code point to #{name} as glibc's iconv does" do
        pending! "glibc's iconv is the reference; this build converts through another iconv" unless runs_against_glibc?
        expected_bytes = fixture(name, "encode").to_h { |key, value| {key[2..].to_i(16), value} }
        mismatches = [] of String
        (0..0x10FFFF).each do |code_point|
          next if 0xD800 <= code_point <= 0xDFFF
          expected = expected_bytes[code_point]?
          text = code_point.chr.to_s
          if expected && !expected.empty?
            actual = begin
              text.encode(name).hexstring.upcase
            rescue error : ArgumentError
              "error (#{error.message})"
            end
            mismatches << "U+%04X: glibc %s, here %s" % {code_point, expected, actual} unless actual == expected
          elsif expected && tag_character?(code_point)
            # Written as nothing by glibc; see `tag_character?`.
          elsif expected
            mismatches << "U+%04X: glibc writes nothing" % code_point
          else
            # Not in the fixture: glibc refuses it, so it must not encode.
            actual = text.encode(name, invalid: :skip)
            mismatches << "U+%04X: glibc refuses it, here %s" % {code_point, actual.hexstring.upcase} unless actual.empty?
          end
        end
        mismatches.first(20).should eq([] of String)
      end
    end

    it "reads CP874, MACCYRILLIC and CP932 under their other iconv names" do
      pending! "glibc's iconv is the reference; this build converts through another iconv" unless runs_against_glibc?
      {"874", "IBM874", "cp874"}.each { |name| String.new(Bytes[0x80, 0xA1], name).should eq("€ก") }
      {"MAC-CYRILLIC", "MacCyrillic", "MAC-UK", "MACUKRAINIAN"}.each { |name| String.new(Bytes[0xA2, 0xFF], name).should eq("Ґ¤") }
      {"WINDOWS-31J", "MS932", "CSWINDOWS31J", "SJIS-WIN", "SJIS-OPEN"}.each { |name| String.new(Bytes[0x82, 0xA0], name).should eq("あ") }
      {"CP874", "MACCYRILLIC", "CP932"}.each do |name|
        io = IO::Memory.new("A".encode(name))
        io.set_encoding(name)
        io.gets_to_end.should eq("A")
      end
    end
  end
{% end %}
