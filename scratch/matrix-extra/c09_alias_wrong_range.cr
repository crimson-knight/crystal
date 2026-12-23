module App
  private alias Limits = Crystal::MethodBounds
  @[Limits(x: 5..1)]
  def self.read(x : Int32)
    x
  end
end
puts App.read(1)
