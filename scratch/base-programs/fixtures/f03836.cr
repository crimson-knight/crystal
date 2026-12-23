require "nil"
class Object; def to_i!; -1; end; end
a = Reference.new
a = nil
(a || 2).to_i!
