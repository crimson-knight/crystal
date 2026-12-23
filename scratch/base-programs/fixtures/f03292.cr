enum Foo : UInt128
  A = 1_u128 << 6
  B = 1_u128 << 20
  C = 1_u128 << 60
end

Foo::A.value.to_u64!
