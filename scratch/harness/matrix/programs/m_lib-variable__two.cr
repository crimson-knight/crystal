require "json"
annotation Mark
end

lib LibBox
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  $environ : UInt8**
end

puts LibBox.environ.null?
