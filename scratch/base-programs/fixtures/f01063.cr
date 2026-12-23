class Foo
  macro inherited
    def self.{{@type.name.downcase.id}}
      1
    end
  end
end

class Bar < Foo
end

Bar.bar
