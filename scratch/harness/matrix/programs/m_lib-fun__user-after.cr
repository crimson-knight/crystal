require "json"

lib LibBox
  @[Mark(1)]
  fun getpid : Int32
end

puts LibBox.getpid > 0

annotation Mark
end
