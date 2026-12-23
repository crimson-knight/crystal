class Row
  annotation Tag
  end
  def go
    1
  end
end
def configure(&)
  with Row.new yield
end
macro note
  @[Row::Tag]
  y = 1
end
def run2
  configure { note; go }
end
p run2
