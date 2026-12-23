class Foo
end

class Bar < Foo
end

x = Foo || Bar
x if x.is_a?(Class)
