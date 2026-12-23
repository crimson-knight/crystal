__temp_1 = 3
if __temp_1.size < 5
  ::raise(::IndexError.new("Multiple assignment count mismatch"))
end
a = __temp_1[0]
b = __temp_1[1]
c.foo = __temp_1[2..-4]
d[0] = __temp_1[-3]
e = __temp_1[-2]
f = __temp_1[-1]
