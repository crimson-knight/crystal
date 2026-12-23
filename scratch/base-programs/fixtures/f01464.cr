lib LibC
  fun exit : NoReturn
end

def foo
  yield
end

foo do
  a = 1
  unless a.is_a?(Int32)
    LibC.exit
  end
end

x = 1

foo do
  a = 'a' || 1
  x = a
end

x
