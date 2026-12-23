require "json"
annotation Mark
end

lib LibBox
  @[Mark(1)]
  type Handle = Void*
end

puts LibBox::Handle.class
