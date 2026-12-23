class Box2(T)
  annotation Tag
  end
  macro note
    @[Tag]
    y = 1
  end
  def go
    note
    1
  end
  def self.go
    note
    2
  end
end
p Box2(Int32).new.go + Box2(Int32).go
