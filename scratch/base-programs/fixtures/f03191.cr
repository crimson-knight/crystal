abstract struct Base
end

struct Foo < Base
end

struct Bar < Base
end

x = Foo.new || Bar.new
