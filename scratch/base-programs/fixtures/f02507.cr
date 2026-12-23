def foo(x)
  while false
    x = 'a'
  end
  x
end

foo(1 || false)
