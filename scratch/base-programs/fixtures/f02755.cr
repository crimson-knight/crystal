require "nil"
struct Bool; def to_i!; 1; end; end
a = false
a = nil
a = 2
(a && 3).to_i!
