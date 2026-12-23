struct Number
  def abs; self; end
end

f = ->(x : Int32 | Float64) { x.abs }
f.call(1 || 1.5).to_i!
