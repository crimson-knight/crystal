module Mod(T)
end

abstract struct Sup
  include Mod(Sup)
end

struct Sub < Sup
end

Sub.new.is_a?(Mod(Sup))
