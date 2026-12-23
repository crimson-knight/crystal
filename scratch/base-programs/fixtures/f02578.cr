class Object
  macro x
    def foo
    end

    def bar
    end
  end
end

class Foo
  private x
end

Foo.new.foo
