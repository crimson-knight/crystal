require "json"
annotation Mark
end

macro mark_it(name)
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  value = 1
end

private def mark_it(name)
  name + 1
end

private def go
  mark_it(1)
end

puts go
