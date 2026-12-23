def foo
  while typeof(1 || 'a')
    return ""
  end
end

foo
