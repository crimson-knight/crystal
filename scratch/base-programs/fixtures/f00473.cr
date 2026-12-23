class Foo
end

class Bar < Foo
end

class Baz < Foo
end

a = Bar.new || Baz.new
