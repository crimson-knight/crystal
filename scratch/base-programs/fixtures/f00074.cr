class Supertype
  def foo; end
end

abstract class Abstract < Supertype
  abstract def foo
end

class Concrete < Abstract
end
