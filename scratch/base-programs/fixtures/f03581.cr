class Foo
end

class Bar < Foo
end

class Baz < Foo
end

class Qux < Baz
end

{{ Foo.subclasses.map(&.name).join("-") }}
