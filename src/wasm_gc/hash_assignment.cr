# Ordinary typing preserves the supplied expression's type when the
# hash has values of several types.
module HashAssignment(K, V)
  # Adds a pair or replaces only the existing value and returns it.
  def []=(key : K, value : V) : V
    position = key_index(key)
    if position == @list_of_keys.wasm_size
      @list_of_keys << key
      @list_of_values << value
    else
      @list_of_values[position] = value
    end
    value
  end
end
