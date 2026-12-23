def foo(&block : ->)
  foo(block)
end

def foo(block)
  1
end

foo { }
