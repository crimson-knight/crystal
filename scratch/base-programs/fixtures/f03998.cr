struct Nil; def to_i!; 0; end; end
def foo(x)
  return if x == 1
  1
end

foo(2).to_i!
