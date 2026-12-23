class B(T)
end
class C < B(typeof(begin
  @[Bounds(x: 1..2)]
  1
 end))
end
