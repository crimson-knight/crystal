module M
  @a = 1
end

class A
  @a = 2
end

class B < A
  include M
end

B.new.@a
