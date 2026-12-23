class Reference
  def method(other : Reference)
    1
  end

  def method(other)
    2
  end
end

module Moo
end

module Moo::Sub
  include Moo
end

class File2
  include Moo::Sub
end

file = File2.new
file2 = file.as(Moo)

file.method(file2)
