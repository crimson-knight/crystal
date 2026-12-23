class Foo
end

class Bar < Foo
end

class Foo
  def foo : Foo.class
    {{ @type }}
    1 == 1 ? Foo : Bar
  end
end

Foo.new.foo
