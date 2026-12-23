module Namespace
  class Foo
    protected def foo
    end
  end

  class Bar
    def bar
      Foo.new.foo
    end
  end

  class Baz < Bar
    def initialize
      @bar = Bar.new
    end

    def bar
      @bar.bar
    end
  end
end

Namespace::Baz.new.bar
