lib LibC
  fun exit(Int32) : NoReturn
end

def bar(x)
  x
end

def foo
  bar(yield 1)
end

foo do |x|
  LibC.exit(0) unless false
end
