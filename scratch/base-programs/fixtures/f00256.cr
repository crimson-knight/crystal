def foo; yield; end

foo do
  if 1 == 1
    next 1
  end
  false
end
