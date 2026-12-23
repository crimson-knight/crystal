struct Float
  def &+(other)
    self + other
  end
end

f = ->(x : Int32 | Float64) { x &+ 1 }
f.call(1).to_i!
