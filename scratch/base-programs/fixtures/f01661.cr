macro foo(x)
  {{x}}
end

a = uninitialized Int32
foo(a)
