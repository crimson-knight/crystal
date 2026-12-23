class Foo
end

class Bar < Foo
end

a = 1 || Foo.new || Bar.new
case a
in Foo
end
