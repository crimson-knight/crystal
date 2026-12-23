def bar : Int32
  1
end

def foo
  if true && (x = bar) > 0
    x
  else
    0
  end
end
foo
