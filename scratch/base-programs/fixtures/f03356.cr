require "prelude"

def foo
  begin
    raise "foo"
  rescue
    return 5
  end
end

foo
