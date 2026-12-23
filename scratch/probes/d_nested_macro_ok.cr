macro outer
  inner
end
macro inner
  @[Bounds(x: 1..2)]
  def a(x : Int32) : Int32
    x
  end
end
module M
  outer
end
