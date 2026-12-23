struct Char
  def to_i!
    10
  end
end

a = 1
while a.to_i! == 1
  a = 'a'
end
a.to_i!
