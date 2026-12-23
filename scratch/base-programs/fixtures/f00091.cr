class Foo(T)
  A = 1
end

alias Rec = Int32 | Foo(Rec)

Rec::A
