lib LibMylib
  struct Struct
    x : Int32
    y : Int32
  end
end

class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

f = ->(s : LibMylib::Struct) {
  Global.x &+= s.x
  Global.x &+= s.y
}

s = LibMylib::Struct.new
s.x = 10
s.y = 20
f.call(s)

Global.x
