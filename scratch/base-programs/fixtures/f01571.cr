class Foo
  def foo : String | Int32
    {{ @type }}
    1
  end
end

Foo.new.foo
