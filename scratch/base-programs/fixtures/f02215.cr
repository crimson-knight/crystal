def foo(x : Int32) forall Int32
  true
end

def foo(x : Int32)
  'a'
end

{foo(1), foo("")}
