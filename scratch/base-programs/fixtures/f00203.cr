enum Color1
  Red
end

enum Color2
  Red
end

struct Int
  def +(x : Color1)
  end

  def +(x : Color2)
  end
end

class Zed
  def +(other : Char)
  end
end

a = 1 || Zed.new
a + :red
