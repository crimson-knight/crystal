struct Nil; def to_i!; 0; end; end
class Object; def to_i!; -1; end; end
a = Reference.new
a = nil
(a && 2).to_i!
