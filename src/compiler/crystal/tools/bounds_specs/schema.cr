module Crystal::BoundsSpecs
  class Error < Exception
  end

  # OpenAPI 3.1 uses JSON Schema types, including "null" for nilable fields.
  class Schema
    include JSON::Serializable

    @type : String | Array(String)
    @minimum : BoundsAnnotation::Edge?
    @maximum : BoundsAnnotation::Edge?
    @[JSON::Field(key: "minLength")]
    @minimum_length : Int128?
    @[JSON::Field(key: "maxLength")]
    @maximum_length : Int128?
    @[JSON::Field(key: "minItems")]
    @minimum_items : Int128?
    @[JSON::Field(key: "maxItems")]
    @maximum_items : Int128?
    @items : Schema?
    @[JSON::Field(key: "enum")]
    @list_of_values : Array(BoundsAnnotation::Scalar | Nil)?

    def initialize(@type : String)
    end

    def initialize(bound : BoundsAnnotation)
      if element = bound.element_type
        kind = "array"
        @items = Schema.new(Schema.scalar_type(element))
        @minimum_items = bound.minimum.as?(Int128)
        @maximum_items = bound.maximum.as?(Int128)
      else
        kind = Schema.scalar_type(bound.value_type)
        if bound.length?
          @minimum_length = bound.minimum.as?(Int128)
          @maximum_length = bound.maximum.as?(Int128)
        else
          @minimum = bound.minimum
          @maximum = bound.maximum
        end
      end
      @type = bound.nullable? && kind != "null" ? [kind, "null"] : kind
      if allowed = bound.list_of_values
        values = [] of BoundsAnnotation::Scalar | Nil
        values.concat(allowed)
        values << nil if bound.nullable?
        @list_of_values = values
      end
    end

    def self.scalar_type(type : Type) : String
      case type
      when type.program.nil_type         then "null"
      when type.program.string           then "string"
      when type.program.bool             then "boolean"
      when IntegerType, type.program.int then "integer"
      when FloatType                     then "number"
      else
        raise Error.new("cannot derive a scalar schema for #{type}")
      end
    end
  end
end
