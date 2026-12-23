class Foo
  macro inherited
    @@x = 1

    def self.x
      @@x
    end
  end
end

class Bar < Foo
end

Bar.x
