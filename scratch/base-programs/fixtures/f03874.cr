lib LibFoo
  type Foo = Void*
end

class Class
  def foo(x)
    x
  end
end

x = 1
LibFoo::Foo.foo(x)
Pointer(Void).foo(x)
