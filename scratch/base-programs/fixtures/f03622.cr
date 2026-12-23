class String
  def bytesize
    @bytesize
  end
end

macro foo(x, y)
  {{x}} &+ {{y}}.bytesize &+ 1
end

foo y: "foo", x: 2
