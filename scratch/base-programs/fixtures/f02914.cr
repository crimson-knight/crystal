lib LibC
  struct Foo
    x : Int32
  end
end

def foo(f)
  f.x = 2
  f
end

f1 = LibC::Foo.new
f1.x = 1

f2 = foo(f1)

f1.x
