def foo
  x = 1
  if x.is_a?(Char)
    yield x
  else
    yield x
  end
end

foo { |x| }
