alias Foo = Bool | Array(Foo)

a = false.as(Foo)
if a
  1
else
  2
end
