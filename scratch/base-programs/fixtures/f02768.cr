module Moo
  class Custom
    def initialize
      @value = 0
    end

    def <<(element)
      @value &+= element
    end

    def value
      @value
    end
  end
end

custom = Moo::Custom {1, 2, 3}
custom.value
