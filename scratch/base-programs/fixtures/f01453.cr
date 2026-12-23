module M
  @a = 1
end

module N
  @a = 2
end

class B
  include N
  include M
end
