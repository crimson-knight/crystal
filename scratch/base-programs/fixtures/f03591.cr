class Object
  def class_name : String
    {{@type.name.stringify}}
  end
end

class Foo
  @@children : Pointer(Foo)
  @@children = Pointer(Foo).malloc(1_u64)

  def self.children
    @@children
  end
end

Foo.children.value = Foo.new
Foo.children.value.class_name

class Bar < Foo; end

Foo.children.value = Bar.new
Foo.children.value.class_name

class Baz < Bar; end
Foo.children.value = Baz.new
Foo.children.value.class_name
