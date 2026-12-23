require "prelude"

def foo
  if false
    return 0
  end
end

foo.nil? ? 1 : 0
