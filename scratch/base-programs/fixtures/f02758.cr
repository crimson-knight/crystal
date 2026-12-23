struct Nil; def to_i!; 0; end; end
struct Bool; def to_i!; 1; end; end
a = 2
a = true
a = nil
(a && 3).to_i!
