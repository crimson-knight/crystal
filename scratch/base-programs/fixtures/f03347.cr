require "prelude"

begin
  x = 42
rescue
end

if x.is_a?(Int32)
  x
else
  21
end
