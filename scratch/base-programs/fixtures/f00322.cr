def foo
  yield
end

value = true ? 1 : nil
foo do
  value ? nil : nil
end
value ? 10 : 20
