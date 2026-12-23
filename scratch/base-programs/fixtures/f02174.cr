class Foo(T)
  @x : Array(*T)
  def initialize(value : ::Array(*T))
    @x = value
  end
end
