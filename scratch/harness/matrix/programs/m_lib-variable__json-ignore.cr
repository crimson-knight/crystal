require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(ignore: true)]
  $environ : UInt8**
end

puts LibBox.environ.null?
