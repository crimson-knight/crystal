class Foo
  def foo_something
    yield 1
    yield 2
    yield 3
  end

  macro method_missing(call)
    {{call.name.id}}_something {{call.block}}
  end
end

a = 0
Foo.new.foo do |x|
  a &+= x
end
a
