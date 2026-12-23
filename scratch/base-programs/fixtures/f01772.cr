class Foo
  class Bar
    class Baz
    end
  end
end

class Quz < Foo
end

Quz::Bar::Baz
