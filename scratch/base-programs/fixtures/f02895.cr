def foo : Nil
  yield Pointer(Bool).new(0).value
  nil
end

def bar
  x = 11111
  foo do |y|
    x = 22222 if y
  end
  x
end

bar
