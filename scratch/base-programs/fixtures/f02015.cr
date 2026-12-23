class Foo
  private macro foo
    def bar
      1
    end
  end
end

class Bar < Foo
  foo
end

Bar.new.bar
