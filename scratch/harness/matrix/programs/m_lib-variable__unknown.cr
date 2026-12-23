require "json"
annotation Mark
end

lib LibBox
  @[NoSuchName]
  $environ : UInt8**
end

puts LibBox.environ.null?
