struct Nil; def to_i!; 0; end; end

def foo
  yield
end

foo do
  if 1 == 1
    1
  else
    next
  end
end.to_i!
