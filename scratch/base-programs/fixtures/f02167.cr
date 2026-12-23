lib LibFoo
  type X = Int32
end
class Foo
  @x : LibFoo::X
  def initialize(value)
    @x = value
  end
end
