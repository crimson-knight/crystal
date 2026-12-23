class Foo(T)
  macro inherited
    def self.method
      1
    end
  end
end

class Klass < Foo(Int32)
end

Klass.method
