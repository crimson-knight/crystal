struct Nil
  def ===(other)
    true
  end
end

a = 1 || nil
case a
in nil
in Int32
end
