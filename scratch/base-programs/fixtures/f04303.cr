__temp_1 = 2
if __temp_1.size != 2
  ::raise(::IndexError.new("Multiple assignment count mismatch"))
end
a[0] = __temp_1[0]
b[1] = __temp_1[1]
