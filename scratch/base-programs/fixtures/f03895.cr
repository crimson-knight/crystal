class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

def foo
  Global.x = 2
  3
end

foo.class.crystal_type_id

Global.x
