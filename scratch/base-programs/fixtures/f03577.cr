macro foo(&block)
  bar {{block}}
end

def bar
  yield 1
end

foo do |x|
  x &+ 1
end
