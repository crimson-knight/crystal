struct Bar
  def initialize(@x : Int32)
  end
end

A = Bar.new(41)

v1 = A
v1
