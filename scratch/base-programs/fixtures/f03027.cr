class Class
  def name : String
    {{ @type.name.stringify }}
  end

  def foo
    name
  end
end

class Foo
end

ptr = Pointer(Foo.class).malloc(1_u64)
ptr.value = Foo
ptr.value.foo

class Bar < Foo; end
ptr.value = Bar
ptr.value.foo

class Baz < Bar; end
ptr.value = Baz
ptr.value.foo

class Qux < Baz; end
ptr.value = Qux
ptr.value.foo
