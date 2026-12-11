# flags: -Dwithout_iconv
# error: String#encode and String.new(bytes, encoding) have no encoding engine under -Dwithout_iconv
puts "café".encode("ISO-8859-1").size
