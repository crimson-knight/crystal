def foo
  if yield
    return nil
  end
  Reference.new
end

foo { false }.nil?
