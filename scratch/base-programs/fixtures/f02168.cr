lib LibFoo
  type X = Int32
end
class Foo
  @x : LibFoo::X
  def initialize(value : ::LibFoo::X)
    @x = value
  end
end
