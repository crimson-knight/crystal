lib LibC
  struct Foo
    a : Int32
  end
end

fun foo(x : LibC::Foo*) : Int32
  x.value.a
end

f = LibC::Foo.new
f.a = 1

foo pointerof(f)
