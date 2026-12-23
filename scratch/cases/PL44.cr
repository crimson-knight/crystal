macro take(x)
  1
end
class Taker
  def spare
    take(begin
      @[Bounds(x: 1..2)]
      y = 1
      y
    end)
  end
end
