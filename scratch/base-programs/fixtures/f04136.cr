@[TargetFeature("+sve,+sve2", cpu: "apple-m1")]
def sve2_smoke_test : Nil
  asm("ext z0.b, { z1.b, z2.b }, #0" :::: "volatile")
  nil
end

sve2_smoke_test
