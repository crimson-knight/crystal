def foo
  x = uninitialized NoReturn
  if 1
    x = yield
  end
  x
end

def bar
  foo { return }
end

bar
