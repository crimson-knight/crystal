alias First = Tuple(Int8, Int8)
alias Second = Tuple(Int16, Int16)
module Inner
  annotation Second
  end
  @[Second]
  puts 1
end
p First.new(1_i8, 2_i8).crystal_type_id
p Second.new(1_i16, 2_i16).crystal_type_id
