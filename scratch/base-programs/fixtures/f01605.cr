macro foo
  bar({{yield}})
end

def bar(value)
  value
end

def baz
  1
end

foo do
  baz
end
