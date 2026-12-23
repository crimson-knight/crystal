require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(key: "renamed")]
  $environ : UInt8**
end

puts LibBox.environ.null?
