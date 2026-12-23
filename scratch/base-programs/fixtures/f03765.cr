ptr = Pointer({x: Int32, y: String}).malloc(1_u64)

# Here the compiler should reorder the values to match
# the type inside the pointer
ptr.value = {y: "hello", x: 42}

ptr.value[:x]
