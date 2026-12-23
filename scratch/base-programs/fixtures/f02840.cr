def foo(x : Value)
  yield 1
end

def foo(x : Int)
  yield 2
end

def bar
  a = 1; a = 1.1
  foo(a) do |i|
    yield i
  end
end

x = 0
bar { |i| x = i }
x
