require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(key: "renamed")]
  fun getpid : Int32
end

puts LibBox.getpid > 0
