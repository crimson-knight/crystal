require "json"
annotation Mark
end

lib LibBox
  @[NoSuchName]
  fun getpid : Int32
end

puts LibBox.getpid > 0
