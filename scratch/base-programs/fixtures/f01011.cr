class Foo(T)
end

class Bar(T) < Foo(T)
    def initialize()
        super()
    end
end

Bar(Float32).new
