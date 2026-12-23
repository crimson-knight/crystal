def new:x:y:z(x __temp_cd6ae5dd_1, y __temp_cd6ae5dd_2, z __temp_cd6ae5dd_3)
  _ = allocate
  _.initialize(x: __temp_cd6ae5dd_1, y: __temp_cd6ae5dd_2, z: __temp_cd6ae5dd_3)
  if _.responds_to?(:finalize)
    ::GC.add_finalizer(_)
  end
  _
end
