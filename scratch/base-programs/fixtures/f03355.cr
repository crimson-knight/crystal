require "prelude"

begin
  ((raise "foo").bar).baz
rescue ex
  ex.message
end
