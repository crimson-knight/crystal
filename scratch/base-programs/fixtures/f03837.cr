class Object; def to_i!; -1; end; end
a = nil
a = Reference.new
(a || 2).to_i!
