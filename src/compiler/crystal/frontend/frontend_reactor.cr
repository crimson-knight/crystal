require "ecr/lexer"
require "./incremental_session"

module Crystal
  # File-backed WASI reactor adapter around a singleton `FrontendIncrementalSession`.
  #
  # Response statuses written to `RESPONSE_PATH`:
  # - `"ok"` (exit code `0`): check succeeded (`mode` is `"cold_full"`, `"unchanged"`, or `"incremental_retype"`).
  # - `"error"` (exit code `1`): syntax, macro, ECR, type, or request-validation error in `list_of_diagnostics`,
  #   or `"reactor_fault"` when the request JSON/path itself is unreadable.
  # - `"refused"` (exit code `2`): edit changed structure, target, profile, `CRYSTAL_PATH`, or macro inputs outside
  #   method-body reuse; the kept state is cleared so the host may restore its linear-memory checkpoint or run a
  #   fresh cold check.
  module FrontendReactor
    REQUEST_PATH  = "/cache/request.json"
    RESPONSE_PATH = "/cache/response.json"

    private SESSION = FrontendIncrementalSession.new

    # Reads a `FrontendCheckRequest` JSON payload from *request_path*, runs
    # `FrontendIncrementalSession#check`, writes the `FrontendCheckResponse` JSON
    # to *response_path*, and returns `response.exit_code` (`0`, `1`, or `2`).
    def self.check_from_files(
      request_path : String = REQUEST_PATH,
      response_path : String = RESPONSE_PATH,
      *,
      pause_before_full : Bool = false,
      confirming : UInt32? = nil,
    ) : UInt8
      # The previous program's budget ends before request ingestion.
      # Session#check validates and installs this request's own limit.
      FrontendMemoryLimit.reset
      request = FrontendCheckRequest.from_json(File.read(request_path))
      response = SESSION.check(request, pause_before_full: pause_before_full, confirming: confirming)
      # Writing Bytes avoids a per-request IO::Buffered output allocation
      # kept alive with the closed descriptor until finalization.
      File.write(response_path, response.to_json.to_slice)
      response.exit_code
    rescue ex : JSON::Error | IO::Error | Crystal::Error | ::ECR::Lexer::SyntaxException | OverflowError | ArgumentError | InvalidByteSequenceError
      SESSION.reset
      fallback = FrontendCheckResponse.new(
        status: "error",
        mode: "reactor_fault",
        list_of_diagnostics: [
          FrontendDiagnostic.new(message: "#{ex.class}: #{ex.message}"),
        ],
      )
      begin
        File.write(response_path, fallback.to_json.to_slice)
      rescue IO::Error
        # Response path is unwritable; exit_code communicates failure to host.
      end
      FrontendCheckResponse::EXIT_ERROR
    end

    # Clears any retained typed program in the reactor's `FrontendIncrementalSession`
    # so the next `check_from_files` call performs a cold full check.
    def self.reset_session : Nil
      FrontendMemoryLimit.reset
      SESSION.reset
    end
  end
end
