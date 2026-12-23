struct Pair
  getter left : Int32
  getter right : Int32

  def initialize(@left : Int32, @right : Int32)
  end

  @[NoInline]
  def sum : Int32
    @left + @right
  end
end

values = [Pair.new(10, 20), Pair.new(30, 40)]
puts values.map(&.sum).join(",")
