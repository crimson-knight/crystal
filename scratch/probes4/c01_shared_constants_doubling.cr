module Sizes
  S0 = 1_u64
  S1 = S0 + S0
  S2 = S1 + S1
  S3 = S2 + S2
  S4 = S3 + S3
  S5 = S4 + S4
  S6 = S5 + S5
  S7 = S6 + S6
  S8 = S7 + S7
  S9 = S8 + S8
  S10 = S9 + S9
  S11 = S10 + S10
  S12 = S11 + S11
  S13 = S12 + S12
  S14 = S13 + S13
  S15 = S14 + S14
  S16 = S15 + S15
  S17 = S16 + S16
  S18 = S17 + S17
  S19 = S18 + S18
  S20 = S19 + S19
  S21 = S20 + S20
  S22 = S21 + S21
  S23 = S22 + S22
  S24 = S23 + S23
  S25 = S24 + S24
  S26 = S25 + S25
  S27 = S26 + S26
  S28 = S27 + S27
  S29 = S28 + S28
  S30 = S29 + S29
  S31 = S30 + S30
  S32 = S31 + S31
  S33 = S32 + S32
  S34 = S33 + S33
  S35 = S34 + S34
  S36 = S35 + S35
  S37 = S36 + S36
  S38 = S37 + S37
  S39 = S38 + S38
  S40 = S39 + S39
end
def read(x : UInt64)
  x
end
{% unless flag?(:docs) %}
  @[Bounds(x: 1..Sizes::S40)]
  def bounded(x : UInt64)
    x
  end
{% end %}
puts read(Sizes::S40)
