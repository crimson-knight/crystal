class Gen(T)
end

class Foo < Gen(Int32)
end

f = ->(x : Gen(Int32)) {}
f.call(Foo.new)
