class Foo
  @a : Int32 = (begin
  {% if false %}
  @[Bounds(x: 1..2)]
  {% end %}
  1
 end)
end
