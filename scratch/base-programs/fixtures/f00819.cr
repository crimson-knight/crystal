class Object
  macro property(name)
    def {{name}}=(@{{name}})
    end

    def {{name}}
      @{{name}}
    end
  end
end

class Foo
  # Hello
  property bar
end
