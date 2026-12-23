def foo
  if 1 == 1
    if 2 == 2
      a = 'a'
      return 2
    else
      a = false
      return 3
    end
  else
    a = 1
  end
  a
end

foo
