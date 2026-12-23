macro foo(*, arg1)
  1
end

macro foo(*, arg2)
  "foo"
end

foo(arg1: true)
