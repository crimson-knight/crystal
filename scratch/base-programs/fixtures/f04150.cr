def foo
  if 1 == 1
    {"foo", 10}
  else
    {"foo", nil}
  end
end

val = foo[1]
val || 20
