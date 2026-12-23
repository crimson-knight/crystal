class Foo
  def foo : String
    {{@type.name.stringify}}
  end
end

Foo.new.foo
