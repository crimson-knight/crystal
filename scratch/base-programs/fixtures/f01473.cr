class A
end

class B(T) < A
end

x = B(String).new.as(A).class

if x.is_a?(B(String).class)
  x
else
  nil
end
