require "json"
annotation Mark
end

class Outer
  @[Deprecated("use other")]
end

def after
  2
end

puts after
