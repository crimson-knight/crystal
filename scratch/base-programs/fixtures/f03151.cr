require "prelude"


lib LibA
  fun a(a : Void* -> Void*)
end

fun b(a : Void* -> Void*)
  LibA.a(a)
end
