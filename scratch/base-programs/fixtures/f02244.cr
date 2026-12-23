class Base
end

class Child < Base
end

class GenericBase(T)
end

class GenericChild(T) < GenericBase(T)
end

def foo(x : GenericBase(Child))
end

foo GenericChild(Base).new
