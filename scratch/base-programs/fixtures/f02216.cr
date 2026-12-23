def foo(x : Int32)
  'a'
end

def foo(x : Int32) forall Int32
  true
end

{foo(1), foo("")}
