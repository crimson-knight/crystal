def foo(x : Union(Int32, String))
  x
end

{foo(1), foo("hi")}
