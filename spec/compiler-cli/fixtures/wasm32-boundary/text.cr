require "./wasm_boundary"
require "json"
require "yaml"
require "compress/gzip"
require "digest/sha256"
require "digest/md5"
require "digest/crc32"
require "base64"

struct ProbeRecord
  include JSON::Serializable
  include YAML::Serializable

  getter first_name : String
  getter count : Int32

  def initialize(@first_name : String, @count : Int32)
  end
end

WasmBoundary.observe("text.string_unicode") do
  text = "Grüße, 世界"
  text.upcase == "GRÜSSE, 世界" && text.size == 9 && text.reverse.reverse == text ? {"works", "String operations and Unicode case mapping"} : {"no", text.upcase}
end

WasmBoundary.observe("text.regex") do
  match = /(?<year>\d{4})-(?<month>\d{2})/.match("released 2026-12")
  replaced = "a1b22c333".gsub(/\d+/) { |digits| digits.size.to_s }
  match && match["year"] == "2026" && replaced == "a1b2c3" ? {"works", "Regex match, named groups and gsub"} : {"no", replaced}
end

WasmBoundary.observe("text.number_format") do
  text = "#{1.5} #{1e20} #{0.1 + 0.2} #{12345.6789.round(2)} #{255.to_s(16)} #{"3.25".to_f}"
  text == "1.5 1.0e+20 0.30000000000000004 12345.68 ff 3.25" ? {"works", "Float and Int printing and parsing"} : {"no", text}
end

WasmBoundary.observe("text.encoding") do
  bytes = "café".encode("ISO-8859-1")
  back = String.new(bytes, "ISO-8859-1")
  bytes.size == 4 && back == "café" ? {"works", "String#encode and String.new with ISO-8859-1"} : {"no", "#{bytes.size} bytes"}
end

WasmBoundary.observe("text.json") do
  record = ProbeRecord.from_json(%({"first_name":"Ada","count":3}))
  record.first_name == "Ada" && record.to_json == %({"first_name":"Ada","count":3}) ? {"works", "JSON::Serializable both ways"} : {"no", record.to_json}
end

WasmBoundary.observe("text.yaml") do
  record = ProbeRecord.from_yaml("first_name: Ada\ncount: 3\n")
  record.count == 3 && record.to_yaml.includes?("first_name: Ada") ? {"works", "YAML::Serializable both ways"} : {"no", record.to_yaml}
end

WasmBoundary.observe("text.gzip") do
  compressed = IO::Memory.new
  Compress::Gzip::Writer.open(compressed, &.print("squeeze " * 100))
  compressed.rewind
  text = Compress::Gzip::Reader.open(compressed, &.gets_to_end)
  text == "squeeze " * 100 ? {"works", "Compress::Gzip round trip (#{compressed.size} bytes)"} : {"no", "round trip changed the text"}
end

WasmBoundary.observe("text.digest") do
  sha = Digest::SHA256.hexdigest("abc")
  md5 = Digest::MD5.hexdigest("abc")
  crc = Digest::CRC32.checksum("abc")
  if sha == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" && md5 == "900150983cd24fb0d6963f7d28e17f72" && crc == 0x352441c2
    {"works", "Digest::SHA256, MD5 and CRC32"}
  else
    {"no", "#{sha} #{md5} #{crc}"}
  end
end

WasmBoundary.observe("text.base64") do
  Base64.decode_string(Base64.strict_encode("hi there")) == "hi there" ? {"works", "Base64"} : {"no", "round trip changed"}
end
