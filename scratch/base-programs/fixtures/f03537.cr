class Foo
  macro foo
    def bar
      1
    end
  end

  foo
end

foo = Foo.new
foo.bar
