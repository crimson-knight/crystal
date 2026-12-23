class Foo(X)
  macro inherited
    def self.{{@type.name.downcase.id}}
      1
    end
  end
end

class Bar < Foo(Int32)
end

class Baz < Bar
end

Baz.baz
