class A
end
class B < A
end
class Foo
  @x : A
  def initialize(value : ::A)
    @x = value
  end
end
