def foo(x)
  bar(x, -> {})
end

def bar(x, proc)
end

foo(1)
