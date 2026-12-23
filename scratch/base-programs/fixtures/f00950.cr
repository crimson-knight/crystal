def foo
  begin
    x = 99 if false
  rescue
    return 10
  end

  x
end

foo
