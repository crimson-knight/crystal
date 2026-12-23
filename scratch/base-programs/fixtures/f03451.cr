class Counter
  def make_adder(step : Int32) : Proc(Int32, Int32)
    base = ARGV.size &+ step
    ->(n : Int32) { n &+ base }
  end
end
