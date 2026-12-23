struct Nil
  def to_i!
    0
  end
end

f = ->(x : Int32 | Nil) {
  x
}
f.call(1).to_i!
