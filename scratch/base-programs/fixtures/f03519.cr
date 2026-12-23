require "prelude"

lib Moo
  struct Type
    func : (Type*) -> Int32
  end
end

p = Pointer(Moo::Type).malloc(1)
p.value.func = -> (t: Moo::Type*) { 10 }
p.value.func.call(p)
