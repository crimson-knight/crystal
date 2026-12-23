class Supertype(T)
  def foo; end
end

abstract class Abstract(T) < Supertype(T)
  abstract def foo
end

class Concrete(T) < Abstract(T)
end
