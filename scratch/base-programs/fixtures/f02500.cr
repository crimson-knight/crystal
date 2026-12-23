class Cxx
end

module A(T)
end

module B
  include A(Cxx)
end
