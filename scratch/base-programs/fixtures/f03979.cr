require "yaml"
require "big"

text = "alpha=1, beta=22, gamma=333"
puts text.scan(/([a-z]+)=([0-9]+)/).map { |match| "#{match[1]}:#{match[2]}" }.join(" ")
puts text.sub(/b(e+)ta/) { |word| word.upcase }
document = YAML.parse("list:\n  - 1\n  - two\nname: island\n")
puts document["list"].as_a.size, document["name"].as_s
puts({"key" => [1, 2]}.to_yaml)
puts (BigInt.new(2) ** 100 * BigInt.new("123456789")).to_s
puts BigInt.new("987654321987654321") // 12345
