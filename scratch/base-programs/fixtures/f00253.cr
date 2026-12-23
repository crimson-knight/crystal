require "prelude"

class Foo1
end

class Bar1 < Foo1
end

class Foo2
end

class Bar2 < Foo2
end

a = [Foo1.new, Foo2.new, Bar1.new, Bar2.new]
a.map { |x| x }
