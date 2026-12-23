class A
end
class B < A
end
class Foo
  @x : A.class
  def initialize(value)
    @x = value
  end
end
