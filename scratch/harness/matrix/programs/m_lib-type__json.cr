require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(key: "renamed")]
  type Handle = Void*
end

puts LibBox::Handle.class
