require "json"
annotation Mark
end

def go
  [1].each do
    @[Mark(1)]
    @[JSON::Field(key: "renamed")]
    value = 1
  end
  2
end

puts go
