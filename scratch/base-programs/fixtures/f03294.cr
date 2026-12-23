require "prelude"

def foo
  begin
    return 1
  ensure
    1 + 2
  end
end

foo
