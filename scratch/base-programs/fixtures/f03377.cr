@[Extern]
struct Data
  def initialize(@foo : Int32)
  end

  def foo
    @foo
  end
end

f = ->(data : Data) { data.foo }

x = f.call(Data.new(1))
y = f.call(Data.new(2))

x &+ y
