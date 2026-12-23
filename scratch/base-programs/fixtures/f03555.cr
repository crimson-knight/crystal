def bar
  2
end

macro foo(x, y = :bar)
  {{x}} &+ {{y.id}}
end

foo(1)
