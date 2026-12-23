def foo
  arg = nil
  if true || arg.nil?
    return
  end

  arg
end

foo
