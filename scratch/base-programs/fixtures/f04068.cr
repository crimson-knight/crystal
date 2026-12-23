class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

def data
  Global.x &+= 1
  {Global.x, Global.x, Global.x}
end

def test(x, y, z)
  x &+ y &+ z
end

v = test(*data)

Global.x
