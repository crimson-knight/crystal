require "json"
annotation Mark
end

lib LibBox
  type Handle = Void*
end

puts LibBox::Handle.class
