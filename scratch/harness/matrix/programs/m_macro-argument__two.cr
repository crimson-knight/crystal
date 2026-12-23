require "json"
annotation Mark
end

macro drop(text)
  3
end

def go
  drop(begin
    @[Mark(1)]
    @[JSON::Field(key: "renamed")]
    value = 1
  end)
end

puts go
