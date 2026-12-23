require "prelude"

class Foo
end

class Bar < Foo
end

a = [] of {Foo, Foo}
a << {Bar.new, Bar.new}
a[0]
