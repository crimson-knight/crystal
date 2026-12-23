class Foo
  macro method_missing(call)
    def bar
      1
    end

    def qux
    end
  end
end

Foo.new.bar
