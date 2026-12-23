require "prelude"

def foo
  ->{ raise "OH NO" }.call
end

a = 1
begin
  foo
rescue
  a = 2
end
a
