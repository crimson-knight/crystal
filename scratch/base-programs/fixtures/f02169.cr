class A
end
class B < A
end
class Foo
  @x : A
  def initialize(value)
    @x = value
  end
end
