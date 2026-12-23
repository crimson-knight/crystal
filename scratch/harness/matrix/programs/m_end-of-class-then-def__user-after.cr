require "json"

class Outer
  @[Mark(1)]
end

def after
  2
end

puts after

annotation Mark
end
