require "nil"
struct Bool; def to_i!; 1; end; end
a = nil
a = 2
a = false
(a && 3).to_i!
