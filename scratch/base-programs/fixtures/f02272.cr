def self.demo(a : A, &block : A -> B) : B forall A, B
  block.call(a)
end

z = demo(1) do |x|
  x.to_f
end
z
