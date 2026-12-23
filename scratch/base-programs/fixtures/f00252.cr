require "prelude"

class Foo
end

class Bar < Foo
end

a = [] of Foo
a << Bar.new

a.map { |x| x.to_s }

1
