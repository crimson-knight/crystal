struct Nil
  def ===(other)
    self.is_a?(Reference) && other.is_a?(Reference)
  end
end

CONST = nil
case nil
when CONST
  1
else
  2
end
