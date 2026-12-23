class Foo
  def foo : {Int32, Int32}
    {{ @type }}
    {1, 2}
  end
end

Foo.new.foo
