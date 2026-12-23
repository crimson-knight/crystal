macro foo(x)
  {{x}}
end

->(x : Int32) { foo(x) }.call(1)
