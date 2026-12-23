require "json"
annotation Mark
end

lib LibBox
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  type Handle = Void*
end

puts LibBox::Handle.class
