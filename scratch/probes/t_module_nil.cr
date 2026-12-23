module Mark
end
struct Nil
  include Mark
end
@[Bounds(x: :non_nil)]
def a(x : Mark)
end
a(nil)
