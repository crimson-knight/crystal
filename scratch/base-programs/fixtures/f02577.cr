class Object
  macro x
    def foo
    end
  end
end

class Foo
  private x
end

Foo.new.foo
