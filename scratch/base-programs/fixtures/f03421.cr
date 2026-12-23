module Moo
  class Custom(K, V)
    def initialize
      @keys = 0
      @values = 0
    end

    def []=(key, value)
      @keys &+= key
      @values &+= value
    end

    def keys
      @keys
    end

    def values
      @values
    end
  end
end

custom = Moo::Custom {1 => 10, 2 => 20}
custom.keys &* custom.values
