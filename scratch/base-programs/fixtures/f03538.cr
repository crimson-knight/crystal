class Object
  macro foo
    def bar
      1
    end
  end
end

class Foo
  foo
end

foo = Foo.new
foo.bar
