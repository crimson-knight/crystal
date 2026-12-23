lib LibC
  fun exit(Int32) : NoReturn
end

def some
  yield(1 || (LibC.exit(1); ""))
end

def foo(*objects)
  bar *objects
end

def bar(objects)
end

some do |value|
  foo value
end
