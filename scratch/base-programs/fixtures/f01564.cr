class Foo
  def foo : Int32
    {{ @type }}
    1
  end
end

Foo.new.foo
