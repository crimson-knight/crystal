require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(ignore: true)]
  type Handle = Void*
end

puts LibBox::Handle.class
