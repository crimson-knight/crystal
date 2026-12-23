require "json"
annotation Mark
end

lib LibBox
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  fun getpid : Int32
end

puts LibBox.getpid > 0
