def foo
  if yield
    return Reference.new
  end
  nil
end

foo { false }.nil?
