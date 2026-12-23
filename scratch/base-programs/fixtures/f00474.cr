class Foo
end

class Bar < Foo
end

class Baz < Foo
end

a = Foo.new || Bar.new || Baz.new
