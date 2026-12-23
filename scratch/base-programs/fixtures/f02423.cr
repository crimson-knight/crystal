abstract struct Foo
end

struct Bar < Foo
  def foo
    1
  end
end

struct Baz < Foo
  def foo
    'a'
  end
end

ptr = Pointer(Foo).malloc(1_u64)
ptr.value = Bar.new
ptr.value = Baz.new
ptr.value.foo
