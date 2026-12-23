macro foo
  x
end

def method
  yield 1
end

method do |x|
  foo
end
