# crystal: strict
class Model
end

class Builder(Model)
end

STDOUT.puts "instance #{Builder(Model)}"
STDOUT.puts Builder.to_s
STDOUT.puts "neighbor #{Builder(UInt8)}"

module Query(Model)
end

STDOUT.puts Query.to_s
STDOUT.puts "instance #{Query(Model)}"
