# crystal: strict

require "json"

module Crystal
  # One compiler diagnostic serialized in the JSON response.
  struct FrontendDiagnostic
    include JSON::Serializable

    getter file : String = ""
    getter line : UInt32? = nil
    getter column : UInt32? = nil
    getter size : UInt32? = nil
    getter message : String = ""

    # Describes an error with optional source coordinates and span.
    def initialize(
      @file : String = "",
      @line : UInt32? = nil,
      @column : UInt32? = nil,
      @size : UInt32? = nil,
      @message : String = "",
    )
    end
  end
end
