class A
end

class B < A
end

class C < A
end

class D < A
end

x = D.new || C.new
x.is_a?(Union(B, C))
