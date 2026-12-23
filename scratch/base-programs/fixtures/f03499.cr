class Gen(T)
end

alias Type = Int32 | Gen(Type)
a = Gen(Int32).new
a.is_a?(Type)
