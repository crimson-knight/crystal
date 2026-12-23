require "prelude"

def foo(&block)
end

class Sup
end

foo do
  Sup.new.is_a?(Sup)
end
