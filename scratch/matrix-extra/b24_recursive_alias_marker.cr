alias Json = Nil | Bool | Array(Json)
@[Bounds(x: :nilable, y: 1..2)]
def read(x : Json, y : Array(Json))
  y.size
end
puts read(nil, [true] of Json)
