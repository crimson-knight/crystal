require "prelude"

def foo
  i = 0
  while i < 50_000
    yield i
    i += 1
  end
end

funcs = [] of -> Int32

foo do |x|
  funcs.push(->{ x })
end

a = 0_i64
funcs.each do |func|
  a += func.call
end
a
