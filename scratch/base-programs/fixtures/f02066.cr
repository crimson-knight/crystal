def foo(&block : -> _)
  bar &block
end

def bar(&block : -> _)
  block
end

foo { 1 }
foo { "hello" }.call
