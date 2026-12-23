class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

def foo
  bar(yield 1)
end

def bar(x)
  Global.x = x
end

foo do |x|
  next x if 1 == 1
  break 0
end
Global.x
