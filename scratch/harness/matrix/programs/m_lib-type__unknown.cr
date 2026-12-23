require "json"
annotation Mark
end

lib LibBox
  @[NoSuchName]
  type Handle = Void*
end

puts LibBox::Handle.class
