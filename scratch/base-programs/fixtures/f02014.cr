class Foo
  private macro foo
    def bar
      1
    end
  end

  foo
end

Foo.new.bar
