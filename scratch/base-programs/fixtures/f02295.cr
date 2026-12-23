def foo(*args)
  return args, *args
end

foo 1, 'a'
