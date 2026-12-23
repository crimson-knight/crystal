require "prelude"

struct Nil; def to_i; 0; end; end

block = 1 || nil
if 1 == 2
  if block
    raise "Oh no"
  end
else
  block
end.to_i
