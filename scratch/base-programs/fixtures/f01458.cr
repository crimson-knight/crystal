module M
  @a : Char = 'c'
end

module N
  @a : Int32 = 1
end

class B
  include N
  include M
end
