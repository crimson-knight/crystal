require "prelude"
def foo; with 1 yield; end

foo do
  succ
end
