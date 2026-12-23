annotation Mark
end
alias First = Tuple(Int8, Int8)
alias Second = Tuple(Int16, Int16)
def read(@[Mark] x)
  Second.new(x, x)
end
p First.new(1_i8, 2_i8).crystal_type_id < Second.new(1_i16, 2_i16).crystal_type_id
p First.new(1_i8, 2_i8).crystal_type_id
p Second.new(1_i16, 2_i16).crystal_type_id
