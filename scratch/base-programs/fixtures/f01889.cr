require "prelude"

class Foo
end

class Bar < Foo
end

a = [] of {x: Foo, y: Foo}
a << {x: Bar.new, y: Bar.new}
a[0]
