require "json"
annotation Mark
end

macro mark_it(name)
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  value = 1
end

alias Pair = Tuple(Int8, Int8)

struct Tuple
  def self.mark_it(name)
    name + 1
  end
end

def go
  Pair.mark_it(1)
end

puts go
