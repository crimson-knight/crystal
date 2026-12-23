require "json"
annotation Mark
end

class Outer
  @[Mark(1)]
end

def after
  2
end

puts after
