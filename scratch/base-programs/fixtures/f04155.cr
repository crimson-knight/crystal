tup1 = {"hello", false}
tup2 = {3}

union1 = tup1 || tup2

tup3 = {42, 'x'}
tup4 = {4}

union2 = tup3 || tup4

ptr = Pointer(typeof(union1, union2)).malloc(1_u64)
ptr.value = union2
val = ptr.value[0]
val.as?(Int32) || 10
