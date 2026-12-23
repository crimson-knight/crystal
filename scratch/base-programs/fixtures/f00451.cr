class Foo
end

class Bar < Foo
end

class Gen(T)
end

Gen(Foo).new
Gen(Bar).new.as(Gen(Foo))
