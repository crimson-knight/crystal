module M
  @a = 1
end

class A
  include M
end

class B < A
  @a = 1
end

class C
  @a = 1
end

class D < C
  include M
end

{B.new.@a, D.new.@a}
