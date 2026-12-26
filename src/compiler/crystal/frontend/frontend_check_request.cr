# crystal: strict

require "json"

module Crystal
  # Typed JSON request consumed by `FrontendIncrementalSession` and the WASI
  # reactor entry point (`src/compiler/frontend_reactor.cr`).
  struct FrontendCheckRequest
    include JSON::Serializable

    getter entry_filename : String = ""
    getter target : String = ""
    getter target_profile_path : String = ""
    getter prelude : String = "prelude"
    getter list_of_defines : Array(String) = [] of String
    getter list_of_excluded_warning_paths : Array(String) = [] of String
    # The signed wire value lets us report negative and overflowing caps
    # before narrowing a valid request to the host word.
    getter memory_limit_bytes : Int64 = 0_i64
    @[JSON::Field(key: "force_full")]
    getter? forces_full_recheck : Bool = false

    # Defaults to the host target and prelude. Empty warning exclusions
    # suppress library warnings. A forced check replaces the retained program.
    def initialize(
      @entry_filename : String = "",
      @target : String = "",
      @target_profile_path : String = "",
      @prelude : String = "prelude",
      @list_of_defines : Array(String) = [] of String,
      @list_of_excluded_warning_paths : Array(String) = [] of String,
      @memory_limit_bytes : Int64 = 0_i64,
      @forces_full_recheck : Bool = false,
    )
    end
  end
end
