def foo
  arg = nil
  if 1 == 2 || arg.nil?
    return
  end

  arg
end

foo
