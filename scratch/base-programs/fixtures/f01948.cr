lib LibC
  fun exit(Int32) : NoReturn
end

def foo : Nil
  LibC.exit(0)
  yield
end

def bar(x)
  x
end

def baz
  foo { }
  bar 0
end

baz
