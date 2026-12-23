require "prelude"

class Foo
end

a = nil || Foo.new
a.to_s
