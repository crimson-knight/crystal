macro pass
  return 123
end

def me
  pass
  nil
end

me || 0
