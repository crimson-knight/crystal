def foo(x, y)
  true ? 1 : nil
end

while foo(a = 1, b = 1)
  a = nil
  b = "hello"
end

{a, b}
