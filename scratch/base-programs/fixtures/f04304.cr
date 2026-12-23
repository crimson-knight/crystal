__temp_1 = 2
if __temp_1.size != 2
  ::raise(::IndexError.new("Multiple assignment count mismatch"))
end
a.foo = __temp_1[0]
b.bar = __temp_1[1]
