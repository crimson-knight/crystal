struct Proc
  def self.new(&block : self)
    block
  end
end

alias Func = Int32 -> Int32

a = 2
f = Func.new { |x| x &+ a }
f.call(1)
