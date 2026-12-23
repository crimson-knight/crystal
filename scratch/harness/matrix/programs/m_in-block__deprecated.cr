require "json"
annotation Mark
end

def go
  [1].each do
    @[Deprecated("use other")]
    value = 1
  end
  2
end

puts go
