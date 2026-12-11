# Captures what glibc's iconv gives for one encoding name, for the
# differential spec of the encodings Mica builds from glibc's tables
# (`spec/std/string/encoding_glibc_differential_spec.cr`). Build it with a
# compiler whose standard library converts through glibc's iconv and run it
# on Linux:
#
#     docker run --rm -v $PWD:/w -w /w \
#       crystallang/crystal@sha256:1ed8297a705eae76d88bc146ce83d0b00dc014bb201df6d93c024e20c14dbfce \
#       sh -c 'crystal build --release scripts/capture_glibc_encoding_fixture.cr -o capture &&
#              ./capture CP874 spec/std/data/encoding_glibc &&
#              ./capture MACCYRILLIC spec/std/data/encoding_glibc &&
#              ./capture CP932 spec/std/data/encoding_glibc pairs'
#
# (Crystal 1.22.1 on Ubuntu 26.04, glibc 2.43, linux/arm64; glibc's tables
# are the same on every architecture.) It writes two files:
#
# - `NAME.decode.tsv`: every byte, and with `pairs` every two bytes whose
#   first byte alone does not decode, then a tab and the code points
#   (`U+0041`), or `!invalid` / `!incomplete` for iconv's two errors.
# - `NAME.encode.tsv`: every code point that encodes, then a tab and the
#   bytes in hexadecimal. A code point that is missing does not encode.
name = ARGV[0]? || abort "usage: capture NAME DIRECTORY [pairs]"
directory = ARGV[1]? || abort "usage: capture NAME DIRECTORY [pairs]"
with_pairs = ARGV[2]? == "pairs"

def decode_result(bytes : Bytes, name : String) : String
  String.new(bytes, name).each_char.join(' ') { |char| "U+%04X" % char.ord }
rescue error : ArgumentError
  error.message.to_s.includes?("Incomplete") ? "!incomplete" : "!invalid"
end

File.open(File.join(directory, "#{name}.decode.tsv"), "w") do |file|
  256.times do |first|
    result = decode_result(Bytes[first.to_u8], name)
    file.puts "%02X\t%s" % {first, result}
    next unless with_pairs && result.starts_with?('!')
    256.times do |second|
      file.puts "%02X%02X\t%s" % {first, second, decode_result(Bytes[first.to_u8, second.to_u8], name)}
    end
  end
end

File.open(File.join(directory, "#{name}.encode.tsv"), "w") do |file|
  (0..0x10FFFF).each do |code_point|
    next if 0xD800 <= code_point <= 0xDFFF
    begin
      bytes = code_point.chr.to_s.encode(name)
      file.puts "U+%04X\t%s" % {code_point, bytes.hexstring.upcase}
    rescue ArgumentError
    end
  end
end
