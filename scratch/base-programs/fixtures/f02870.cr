class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

def foo
  a = 1234
  a = yield 1
  Global.x = a
  a
end

foo do |x|
  next x if 1 == 1
  break 0
end
Global.x
