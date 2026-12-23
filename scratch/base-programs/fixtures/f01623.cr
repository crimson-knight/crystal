lib LibFoo
  fun foo(x : Int32*)
end

macro some_macro
  z
end

LibFoo.foo(out z)
some_macro
