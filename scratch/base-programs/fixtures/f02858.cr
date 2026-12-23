def foo
  yield 1
end

foo { |a| x = a }

foo do
  a = 'A'
  a.ord
end
