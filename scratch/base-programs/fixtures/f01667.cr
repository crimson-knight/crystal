macro global(x)
  1
end

def global(x, y)
  'a'
end

{global(1), global(1, 2)}
