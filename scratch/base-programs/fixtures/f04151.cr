ptr = Pointer({Int32 | String, Bool | Char}).malloc(1_u64)

# Here the compiler should cast each value
ptr.value = {42, 'x'}

val = ptr.value[0]
val.as?(Int32) || 10
