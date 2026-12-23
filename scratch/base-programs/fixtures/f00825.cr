macro cls(nr)
  class MyClass{{nr}} end
end

macro cls2(nr)
  cls({{nr}})
end

# Some description
cls2(1)
