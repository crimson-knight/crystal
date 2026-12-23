lib LibC
  fun exit : NoReturn
end

def foo(key)
  foo(key) { LibC.exit }
end

def foo(key)
  if 1 == 1
    return 2
  end
  yield
end

foo 1
