require "json"
annotation Mark
end

lib LibBox
  @[Mark(1)]
  $environ : UInt8**
end

puts LibBox.environ.null?
