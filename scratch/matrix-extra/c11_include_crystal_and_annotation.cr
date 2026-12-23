module App
  include Crystal
  @[Bounds(x: 5..1)]
  def self.read(x : Int32)
    x
  end
end
puts App.read(1)
