def foo
  if 1 == 2
    tup1 = {x: 21, y: "foo"}
    tup2 = {x: 3}
    union1 = tup1 || tup2
    union1
  else
    tup3 = {y: "bar", x: 42}
    tup4 = {x: 4}
    union2 = tup3 || tup4

    # Here the compiler should reorder the values inside
    # tup3 inside union2 to match the order of tup1
    union2
  end
end

foo[:x]
