class Foo
end

class Bar < Foo
end

f = Foo.new || Bar.new
f.class
