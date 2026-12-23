annotation Tag
end
macro tagged(name)
  @[{{name}}]
  def tagged_method
  end
end
tagged(Tag)

class Row
  def tagged(name)
    name + 100
  end
end
class Table
  def rows(&)
    with Row.new yield
  end
end
class Wide < Table
  def rows(&)
    super do
      tagged(1)
    end
  end
end
p Wide.new.rows { 1 }
