class A
end

class B < A
end

class C < B
end

x = B || A
if x.is_a?(B.class)
  1
elsif x.is_a?(A.class)
  2
else
  3
end
