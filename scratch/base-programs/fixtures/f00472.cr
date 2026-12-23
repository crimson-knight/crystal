class Foo
end

class Bar < Foo
end

a = Foo.new || Bar.new
