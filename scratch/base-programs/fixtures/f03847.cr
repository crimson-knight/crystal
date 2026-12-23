require "nil"
struct Bool; def to_i!; 1; end; end
a = 2
a = true
a = nil
(a || 3).to_i!
