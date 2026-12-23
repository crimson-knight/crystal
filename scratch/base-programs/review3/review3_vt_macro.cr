class Base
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
end
class Sub < Base
end
x = rand < 2 ? Sub.new : Base.new
p x.go
