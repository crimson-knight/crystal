def new:x:y:z(x __temp_fbcf3d84_1, y __temp_fbcf3d84_2, z __temp_fbcf3d84_3)
  _ = allocate
  _.initialize(x: __temp_fbcf3d84_1, y: __temp_fbcf3d84_2, z: __temp_fbcf3d84_3)
  if _.responds_to?(:finalize)
    ::GC.add_finalizer(_)
  end
  _
end
