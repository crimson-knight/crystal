require "json"
annotation Mark
end

lib LibBox
  @[Deprecated("use other")]
  fun getpid : Int32
end

puts LibBox.getpid > 0
