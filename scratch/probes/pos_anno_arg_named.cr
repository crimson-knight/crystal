annotation Foo
end
@[Foo(a: (begin
  @[Bounds(x: 1..2)]
  1
 end))]
def a
end
