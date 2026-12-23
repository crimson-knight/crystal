class Foo
  macro foo
    123
  end

  def bar
    foo
  end
end

class Bar < Foo
end

a = Pointer(Foo).malloc(1_u64)
a.value = Foo.new
a.value.bar
