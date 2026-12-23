def foo(x, *args, other = 1)
  other
end

def foo(x, *args, other = 1)
  previous_def
end

foo(1, 2, 3, other: 4)
