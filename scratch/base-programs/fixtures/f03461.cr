class Foo
end

class Bar < Foo
end

foo = Bar.new || Foo.new
foo.is_a?(Bar) ? 1 : 2
