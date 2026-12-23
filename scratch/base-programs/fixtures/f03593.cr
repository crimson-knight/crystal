class Object
  def in_object
    in_class(1)
  end
end

class Class
  def in_class(x)
    bar
  end

  def bar : String
    {{@type.name.stringify}}
  end
end

class Foo
end

class Bar < Foo
end

f = Bar.new || Foo.new
f.class.in_object

class Baz < Foo
end

f2 = Baz.new || Foo.new
f2.class.in_object
