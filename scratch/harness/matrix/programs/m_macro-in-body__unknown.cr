require "json"
annotation Mark
end

macro mark_it
  @[NoSuchName]
  value = 1
end

def go
  mark_it
  2
end

puts go
