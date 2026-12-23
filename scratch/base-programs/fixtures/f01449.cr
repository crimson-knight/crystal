module M
  @a : Int32 = 1
end

class A
  @a : Int32 = 2
end

class B < A
  include M
end

B.new.@a
