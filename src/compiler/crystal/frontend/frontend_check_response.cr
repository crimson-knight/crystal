# crystal: strict

require "json"
require "./frontend_diagnostic"

module Crystal
  # Typed JSON response produced by `FrontendIncrementalSession#check`.
  struct FrontendCheckResponse
    include JSON::Serializable

    EXIT_OK      = 0_u8
    EXIT_ERROR   = 1_u8
    EXIT_REFUSED = 2_u8

    getter status : String = "ok"
    getter mode : String = "cold_full"
    getter entry_filename : String = ""
    getter target : String = ""
    getter warnings_count : UInt32 = 0_u32
    getter retyped_defs_count : UInt32 = 0_u32
    getter elapsed_milliseconds : UInt64 = 0_u64
    getter refusal_reason : String = ""
    getter list_of_diagnostics : Array(FrontendDiagnostic) = [] of FrontendDiagnostic

    # Defaults to a successful cold check with zero counts and no diagnostics.
    def initialize(
      @status : String = "ok",
      @mode : String = "cold_full",
      @entry_filename : String = "",
      @target : String = "",
      @warnings_count : UInt32 = 0_u32,
      @retyped_defs_count : UInt32 = 0_u32,
      @elapsed_milliseconds : UInt64 = 0_u64,
      @refusal_reason : String = "",
      @list_of_diagnostics : Array(FrontendDiagnostic) = [] of FrontendDiagnostic,
    )
    end

    # Returns `true` when the front-end check succeeded without errors or refusal.
    def ok? : Bool
      @status == "ok"
    end

    # Returns `true` when incremental re-typing was refused and requires a cold check.
    def refused? : Bool
      @status == "refused"
    end

    # Returns the process-style exit code (`EXIT_OK`, `EXIT_REFUSED`, or `EXIT_ERROR`).
    def exit_code : UInt8
      return EXIT_OK if ok?
      return EXIT_REFUSED if refused?
      EXIT_ERROR
    end
  end
end
