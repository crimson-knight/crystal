module M
  @a : Char = 'a'
end

class A
  @a : Int32 = 1
end

class B < A
  include M
end
