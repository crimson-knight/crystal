def foo
  if true && true
    yield 1
  end
end

def bar(&block)
  block
end

foo do |i|
  bar do
    i
  end
end
