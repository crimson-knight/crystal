class Object
  macro y
    def foo
    end
  end

  macro x
    y
  end
end

class Foo
  protected x
end

Foo.new.foo
