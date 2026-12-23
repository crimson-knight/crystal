struct Nil; def to_i!; 0; end; end

a = 0
b = while a < 10
  a &+= 1
  break a &+ 3 if a > 5
end
b.to_i!
