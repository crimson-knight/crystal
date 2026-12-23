class Foo
end

class Bar < Foo
end

class Baz < Foo
end

class Qux < Foo
end

foo = Bar.new.as(Foo)
foo.is_a?(Bar | Baz)
foo.is_a?(Baz | Qux)
