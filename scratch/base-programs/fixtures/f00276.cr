lib LibC
  fun exit : NoReturn
end

def foo
  key = nil
  if 1 == 2
    yield LibC.exit
  end
  yield 1
end

extra = nil

foo do |key|
  if 1 == 1
    extra = 1
    extra + key
  end
end

extra
