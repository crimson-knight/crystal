class Foo(*T)
  @x : Union(*T)
  def initialize(value : ::Union(*T))
    @x = value
  end
end
