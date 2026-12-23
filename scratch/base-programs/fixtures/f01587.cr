  class Child
    def self.value : Nil
    end
  end

  module ExampleModule
    macro calculate_value
      {% begin %}
        {%
          if method = Child.class.methods.find &.name.stringify.==("value")
            method.raise "Value method must be an instance method."
          else
            raise "BUG: Didn't find value method."
          end
        %}
      {% end %}
    end

    class_getter value : Nil do
      calculate_value
    end
  end

  ExampleModule.value
