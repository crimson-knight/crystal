class Foo
end

class Bar < Foo
end

foo = Foo.new || Bar.new
foo.as(Void*)
