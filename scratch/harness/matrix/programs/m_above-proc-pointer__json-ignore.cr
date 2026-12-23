require "json"
annotation Mark
end

def twice(x : Int32)
  x * 2
end
@[JSON::Field(ignore: true)]
work = ->twice(Int32)
puts work.call(2)
