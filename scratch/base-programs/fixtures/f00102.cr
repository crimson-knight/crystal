class Object
  def itself
    self
  end
end

alias Rec = Int32 | Array(Rec)

a = uninitialized Rec

f = ->(x : Rec) {}
f.call(a.itself)
