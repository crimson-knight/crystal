require "json"

def twice(x : Int32)
  x * 2
end
@[Mark(1)]
work = ->twice(Int32)
puts work.call(2)

annotation Mark
end
