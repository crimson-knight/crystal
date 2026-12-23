def foo(z)
  z
end

def foo(z)
  x = ->{ previous_def }
  x.call
end

foo(1)
