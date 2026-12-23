class Foo
  def foo_something
    1 &+ 2
  end

  macro method_missing(call)
    {{call.name.id}}_something {{call.block}}
  end
end

Foo.new.foo
