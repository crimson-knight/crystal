class Foo
  macro method_missing(call)
    def baz
      1
    end
  end
end

Foo.new.bar
