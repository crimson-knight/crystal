require "prelude"

NAME = "first"

class Holder
  @@name = NAME

  def self.pointer : Pointer(String)
    pointerof(@@name)
  end
end

Holder.pointer.value = "second"
Holder.pointer.value
