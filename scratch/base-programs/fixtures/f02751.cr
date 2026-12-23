struct Nil; def to_i!; 0; end; end
a = 1
a = nil
(a && 2).to_i!
