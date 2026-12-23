class A
end
class B < A
end
class Foo
  @x : A.class
  def initialize(value : ::A.class)
    @x = value
  end
end
