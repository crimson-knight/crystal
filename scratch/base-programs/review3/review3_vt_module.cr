module Notes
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
class Row
  include Notes
end
struct Row2
  include Notes
end
p Row.new.go + Row2.new.go
