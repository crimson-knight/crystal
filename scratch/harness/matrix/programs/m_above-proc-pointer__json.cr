require "json"
annotation Mark
end

def twice(x : Int32)
  x * 2
end
@[JSON::Field(key: "renamed")]
work = ->twice(Int32)
puts work.call(2)
