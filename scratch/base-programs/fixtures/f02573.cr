abstract class Foo
end

class Baz < Foo
end

class Bar(T)
end

Bar(Foo | Int32).new
