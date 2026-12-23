class Foo
  def class_desc : String
    {{@type.name.stringify}}
  end
end

class Bar < Foo
end

class Baz < Bar
end

class Qux < Bar
end

a = Pointer(Foo).malloc(1_u64)
a.value = Qux.new
a.value.class_desc
