class Foo
end

class Bar < Foo
end

(Foo.new || Bar.new).class
