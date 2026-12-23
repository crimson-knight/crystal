require "json"

lib LibBox
  @[Mark(1)]
  type Handle = Void*
end

puts LibBox::Handle.class

annotation Mark
end
