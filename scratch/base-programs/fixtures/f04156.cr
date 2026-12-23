def foo
  if 1 == 2
    tup1 = {"hello", false}
    tup2 = {3}
    union1 = tup1 || tup2
    union1
  else
    tup3 = {42, 'x'}
    tup4 = {4}
    union2 = tup3 || tup4
    union2
  end
end

val = foo[0]
val.as?(Int32) || 10
