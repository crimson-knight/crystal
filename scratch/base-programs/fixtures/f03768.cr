def foo
  if 1 == 2
    {x: 1, y: "foo"} || {x: 3}
  else
    {y: "bar", x: 42}
  end
end

foo[:x]
