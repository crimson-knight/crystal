require "json"
annotation Mark
end

macro mark_it(name)
  @[{{name}}]
  value = 1
end

def go
  mark_it(Deprecated("use other"))
  2
end

puts go
