class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

class Foo
  macro inherited
    Global.x &+= 1
  end
end

class Bar < Foo
end

class Baz < Bar
end

Global.x
