class Foo
end

class Bar < Foo
end

class Baz < Bar
end

{{ Foo.all_subclasses.map(&.name).join("-") }}
