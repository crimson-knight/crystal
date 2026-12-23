def foo(**opts)
  opts
end

def foo(**opts)
  previous_def
end

foo(x: 1, y: 'a')
