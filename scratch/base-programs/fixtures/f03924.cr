class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

def foo(x : ->)
  x.call
end

foo ->{ Global.x = 1 }

Global.x
