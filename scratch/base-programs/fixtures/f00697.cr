require "reference"

class Object
  def equal(expectation)
    expectation == self
  end
end

class Foo(T)
  def ==(other : Foo(U))
    1
  end
end

a = Foo(Int).new
a.equal(a)
