require "json"
annotation Mark
end

def twice(x : Int32)
  x * 2
end
@[NoSuchName]
work = ->twice(Int32)
puts work.call(2)
