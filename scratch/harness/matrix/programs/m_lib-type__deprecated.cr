require "json"
annotation Mark
end

lib LibBox
  @[Deprecated("use other")]
  type Handle = Void*
end

puts LibBox::Handle.class
