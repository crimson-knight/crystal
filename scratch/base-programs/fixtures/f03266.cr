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
  {x: Global.x, y: Global.x, z: Global.x}
end

def test(x, y, z)
end

test(**data)

Global.x
