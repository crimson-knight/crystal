class Foo
  def foo_something
    1
  end

  macro method_missing(call)
    {{call.name.id}}_something
  end
end

Foo.new.foo
