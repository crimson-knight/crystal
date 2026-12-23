def foo
  return 1
ensure
  while true
    return 2
  end
end

foo
