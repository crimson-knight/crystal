class Foo
end

class Bar < Foo
end

f = Foo.new || Bar.new || nil
f.is_a?(Foo) ? 1 : 2
