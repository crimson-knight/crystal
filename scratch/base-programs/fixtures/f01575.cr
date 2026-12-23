class Foo
  def foo(x) : Int32
    {{ @type }}
    x
  end
end

Foo.new.foo(1)
