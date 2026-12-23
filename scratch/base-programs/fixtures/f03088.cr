require "prelude"

class Holder
  @@value : Int32?

  def self.pointer : Pointer(Int32?)
    pointerof(@@value)
  end

  def self.value=(value : Int32?)
    @@value = value
  end
end

Holder.pointer.value = 3
Holder.value = 4
Holder.pointer.value || 0
