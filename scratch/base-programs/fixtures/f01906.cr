class Foo
  class Baz(T)
  end

  module Bar
    class Baz(T) < Foo
      def initialize(x)
      end

      def foo
        'a'
      end
    end
  end
end

Foo::Bar::Baz(Int32).new(1).foo
