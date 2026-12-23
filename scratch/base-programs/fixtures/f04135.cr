lib LibIntrinsics
  fun x86_avx_vzeroall = "llvm.x86.avx.vzeroall"
end

@[TargetFeature(cpu: "x86-64-v3")]
def x86_vzeroall : Nil
  LibIntrinsics.x86_avx_vzeroall
end

x86_vzeroall
