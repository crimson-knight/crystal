require "prelude"

while true
  begin
    raise "oops"
    foo = 12345
  rescue
  end
  break
end
foo
