class Foo
  def foo : Int32
    {{ @type }}
    1 || 2
  end
end

class Bar < Foo
end

x = true ? Foo.new : Bar.new
x.foo
