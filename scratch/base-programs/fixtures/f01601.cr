  module ExampleModule
    macro included
      {% verbatim do %}
        {%
          if method = @type.class.methods.find &.name.stringify.==("value")
            method.raise "Value method must be an instance method."
          else
            raise "BUG: Didn't find value method."
          end
        %}
      {% end %}
    end
  end

  class ExampleClass
    def self.value : Nil
    end

    include ExampleModule
  end
