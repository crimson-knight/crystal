require "json"
annotation Mark
end

lib LibBox
  @[Deprecated("use other")]
  $environ : UInt8**
end

puts LibBox.environ.null?
