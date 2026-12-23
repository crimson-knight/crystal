module Include
  macro foo
    def foo
      1
    end
  end
end

class Parent
  include Include

  foo
end

class Foo < Parent
  foo
end

Foo.new.foo
