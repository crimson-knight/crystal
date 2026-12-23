class Foo
  class Bar
    class Baz < Foo
      def self.foo
        Baz.new.foo
      end

      def foo
        1
      end
    end
  end

  class Baz
  end
end

Foo::Bar::Baz.foo
