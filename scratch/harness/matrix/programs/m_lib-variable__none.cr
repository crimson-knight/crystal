require "json"
annotation Mark
end

lib LibBox
  $environ : UInt8**
end

puts LibBox.environ.null?
