lib LibC
  fun exit : NoReturn
end

def foo(f : -> Int32)
  f.call
end

foo ->{ LibC.exit }
