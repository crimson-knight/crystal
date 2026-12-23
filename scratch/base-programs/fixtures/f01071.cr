abstract class Foo
  macro inherited
    @@bar = new

    def self.bar
      @@bar
    end
  end
end

class Bar < Foo
  def initialize(@name = "foo")
  end

  def name
    @name
  end
end

Bar.bar.name
