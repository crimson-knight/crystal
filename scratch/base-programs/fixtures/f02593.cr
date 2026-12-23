module NS1
  class NS2
    class Foo
      def foo
        Bar.new.bar
      end
    end

    class Bar
      protected def bar
        1
      end
    end
  end
end

NS1::NS2::Foo.new.foo
