class Foo
  def foo : Int32.class
    {{ @type }}
    Int32
  end
end

Foo.new.foo
