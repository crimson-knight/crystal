abstract struct Foo
end

struct Bar < Foo
end

struct Baz < Foo
end

Bar.new || Baz.new
