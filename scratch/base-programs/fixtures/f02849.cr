def foo
  yield 1 || 1.5
end

foo { |x| x }.to_i!
