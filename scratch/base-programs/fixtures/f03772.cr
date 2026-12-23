def foo
  if 1 == 2
    {x: "foo", y: 10}
  else
    {y: nil, x: "foo"}
  end
end

val = foo[:y]
val || 20
