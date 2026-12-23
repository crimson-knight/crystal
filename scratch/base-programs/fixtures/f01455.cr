module M
  @a = 'a'
end

class A
  @a = 1
end

class B < A
  include M
end
