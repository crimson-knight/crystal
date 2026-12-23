def foo
  yield 1
end

foo { |x| x = 2; x }
