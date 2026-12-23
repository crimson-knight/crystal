def foo
  1
end

def foo
  x = ->{ previous_def }
  x.call
end

foo
