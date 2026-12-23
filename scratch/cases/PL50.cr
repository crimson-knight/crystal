class Bucket(T)
end
alias First = Bucket(Int8)
alias Second = Bucket(Int16)
def spare(@[Deprecated] x)
  Second == x
end
p Bucket(Int8).new.crystal_type_id
p Bucket(Int16).new.crystal_type_id
