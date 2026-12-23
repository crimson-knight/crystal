def foo(flag)
  if flag
    {1}
  else
    {*foo(true), 1}
  end
end

foo(false)
