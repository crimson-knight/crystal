def foo
  yield
end

if (a = 'a' || nil) && (b = 2)
  if 1 == 2
    foo { }
  end
  a.ord
else
  1
end
