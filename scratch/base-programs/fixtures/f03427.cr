require "prelude"

class Global
  @@x = 123

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

class Foo
  macro inherited
    @@y : Int32 = Global.x

    def self.y
      @@y
    end
  end
end

class Bar < Foo
  Global.x &+= 1
end

Bar.y
