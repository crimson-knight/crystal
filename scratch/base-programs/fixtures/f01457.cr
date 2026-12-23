module M
  @a = 'c'
end

module N
  @a = 1
end

class B
  include N
  include M
end
