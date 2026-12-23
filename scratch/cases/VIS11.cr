class Crate
  @[Bounds(x: 1..2)]
  def shown(x : Int32)
  end

  @[Bounds(x: 1..2)]
  private def hidden(x : Int32)
  end
end
