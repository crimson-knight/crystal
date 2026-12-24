# crystal: strict

# A compact insertion-ordered map for the managed prelude. Lookup scans the
# small key array so a replacement keeps the original key and position.
class ::Hash(K, V)
  @list_of_keys : Array(K)
  @list_of_values : Array(V)

  # Creates an empty map with separate storage for keys and values.
  def initialize
    @list_of_keys = Array(K).new
    @list_of_values = Array(V).new
  end

  # Returns the number of distinct keys.
  def size : Int32
    @list_of_keys.size
  end

  # Adds a pair or replaces only the existing value.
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

  # Returns the stored value, raising for a missing key.
  def [](key : K) : V
    position = key_index(key)
    raise KeyError.new("Missing hash key") if position == @list_of_keys.wasm_size
    @list_of_values[position]
  end

  # Returns nil for a missing key.
  def []?(key : K) : V?
    @list_of_values[key_index(key)]?
  end

  private def key_index(key : K) : UInt32
    position = 0_u32
    while position < @list_of_keys.wasm_size
      return position if @list_of_keys[position] == key
      position += 1_u32
    end
    position
  end
end
