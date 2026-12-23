class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

class Foo
  macro method_added(d)
    Global.x = 1
  end

  def foo; end
end

Global.x
