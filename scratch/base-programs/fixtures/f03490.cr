class Base
end

class Child < Base
end

class GenericBase(T)
end

class GenericChild(T) < GenericBase(T)
end

GenericChild(Base).new.is_a?(GenericBase(Child))
