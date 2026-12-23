tup1 = {"hello", false}
tup2 = {3}
tup3 = {42, 'x'}

ptr = Pointer(typeof(tup1, tup2, tup3)).malloc(1_u64)
ptr.value = tup3
val = ptr.value[0]
val.as?(Int32) || 10
