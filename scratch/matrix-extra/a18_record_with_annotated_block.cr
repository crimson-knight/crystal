annotation Mark
end
@[Mark("r")]
record Pair, left : Int32, right : Int32 = 2 do
  @[Mark("m")]
  def total
    left + right
  end
end
puts Pair.new(1).total
puts {{ Pair.methods.select(&.annotation(Mark)).size.stringify }}
puts {{ Pair.annotation(Mark) ? "yes" : "no" }}
