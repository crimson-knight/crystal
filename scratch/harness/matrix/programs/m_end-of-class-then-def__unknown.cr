require "json"
annotation Mark
end

class Outer
  @[NoSuchName]
end

def after
  2
end

puts after
