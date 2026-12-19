module Crystal::BoundsSpecs
  # Raised when a checked declaration cannot be exported or exercised.
  class Error < Exception
  end

  # OpenAPI 3.1 uses JSON Schema types, including "null" for nilable fields.
  class Schema
    include JSON::Serializable

    @type : String | Array(String)
    @minimum : BoundsAnnotation::Edge?
    @maximum : BoundsAnnotation::Edge?
    @[JSON::Field(key: "minLength")]
    @minimum_length : UInt32?
    @[JSON::Field(key: "maxLength")]
    @maximum_length : UInt32?
    @[JSON::Field(key: "minItems")]
    @minimum_items : UInt32?
    @[JSON::Field(key: "maxItems")]
    @maximum_items : UInt32?
    @[JSON::Field(key: "items")]
    @item_schema : Schema?
    @[JSON::Field(key: "enum")]
    @list_of_values : Array(BoundsAnnotation::Scalar | Nil)?

    # Describes an array item, preserving nullable scalar elements. Raises
    # Error for an element without a scalar wire representation.
    def initialize(element : Type)
      if element.is_a?(UnionType) && element.union_types.size == 2 && element.union_types.any?(&.nil_type?)
        members = element.union_types
        scalar = members.first.nil_type? ? members.last : members.first
        @type = [Schema.scalar_type(scalar.devirtualize), "null"]
      else
        @type = Schema.scalar_type(element)
      end
    end

    # The schema of an array's items, or nil for an element without a
    # scalar wire representation (a class of the program): the array's
    # length is still described, and its items are left open.
    def self.items?(element : Type) : Schema?
      new(element)
    rescue Error
      nil
    end

    # Maps a checked field to a JSON Schema fragment. Lengths have already
    # passed the compiler's 0..Int32::MAX check before conversion. Bytes are
    # an array of the integers they hold.
    def initialize(bound : BoundsAnnotation)
      element = bound.bytes? ? bound.value_type.program.uint8 : bound.element_type
      if element
        kind = "array"
        @item_schema = Schema.items?(element)
        @minimum_items = bound.minimum.as?(Int128).try(&.to_u32)
        @maximum_items = bound.maximum.as?(Int128).try(&.to_u32)
      else
        kind = Schema.scalar_type(bound.value_type)
        if bound.length?
          @minimum_length = bound.minimum.as?(Int128).try(&.to_u32)
          @maximum_length = bound.maximum.as?(Int128).try(&.to_u32)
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

    # Maps Nil, strings, booleans, integers and floats. Raises Error for
    # types without a scalar wire representation.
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
