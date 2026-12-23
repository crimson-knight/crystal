module M
  @a = 1
end

class A
  include M
end

class B < A
  @a = 1
end

B.new.@a
