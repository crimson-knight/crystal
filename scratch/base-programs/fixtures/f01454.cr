module M
  @a : Int32?
end

module N
  @a : Int32?
end

class B
  include N
  include M
end
