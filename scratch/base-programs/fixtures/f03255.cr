def foo(x : Int32)
end

def foo(x : String)
end

private def bar(x)
  foo(x)
end

bar(1 || "a")
