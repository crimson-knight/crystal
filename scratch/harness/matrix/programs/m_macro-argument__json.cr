require "json"
annotation Mark
end

macro drop(text)
  3
end

def go
  drop(begin
    @[JSON::Field(key: "renamed")]
    value = 1
  end)
end

puts go
