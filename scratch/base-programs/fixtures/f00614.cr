struct Proc
  def self.new(&block : self)
    block
  end
end

lib LibC
  fun foo(x : ->)
end

a = 1
LibC.foo(Proc(Void).new do
  a
end)
