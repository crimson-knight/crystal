class Foo
end

class Bar < Foo
end

Bar.new.as(Foo)
