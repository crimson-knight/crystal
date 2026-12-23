__temp_1 = 3
if __temp_1.size < 3
  ::raise(::IndexError.new("Multiple assignment count mismatch"))
end
a = __temp_1[0..-4]
b = __temp_1[-3]
c = __temp_1[-2]
d = __temp_1[-1]
