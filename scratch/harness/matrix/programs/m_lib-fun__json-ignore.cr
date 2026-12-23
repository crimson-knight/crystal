require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(ignore: true)]
  fun getpid : Int32
end

puts LibBox.getpid > 0
