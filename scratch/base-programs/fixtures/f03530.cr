@[Link("gc", pkg_config: "bdw-gc")]
lib LibCollector
  fun collector_init = GC_init
end

@[Link("fakesysroot", pkg_config: "fakesysroot")]
lib LibFakeSysroot
  fun fake_init = fake_init
end

LibCollector.collector_init
LibFakeSysroot.fake_init
