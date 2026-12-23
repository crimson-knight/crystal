def foo
  if 1 == 2
    {"hello", false}
  else
    {42, 'x'}
  end
end

val = foo[0]
val.as?(Int32) || 10
