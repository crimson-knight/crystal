# WASI reactor entry point for the LLVM-free Crystal front-end compiler.
#
# Built with `-Dwithout_llvm -Dfrontend_no_fibers -Dwithout_main --target wasm32-wasi`.
# The host calls `_initialize` once, writes a JSON `FrontendCheckRequest` to
# `/cache/request.json`, invokes `crystal_frontend_check()`, and reads the
# structured `FrontendCheckResponse` from `/cache/response.json`.
#
# Keeping the live `FrontendIncrementalSession` across calls lets method-body
# edits in an Amber V2 application re-type in milliseconds inside a browser
# Web Worker while rolling back failed edits via a linear-memory snapshot.

{% raise "frontend_reactor.cr must be built with -Dwithout_llvm" unless flag?(:without_llvm) %}

require "log"
require "json"
require "./crystal/annotatable"
require "./crystal/config"
require "./crystal/error"
require "./crystal/exception"
require "./crystal/util"
require "./crystal/warnings"
require "./crystal/gc_tuning"
require "./crystal/progress_tracker"
require "./crystal/crystal_path"
require "./crystal/syntax"
require "./crystal/types"
require "./crystal/program"
require "./crystal/codegen/link"
require "./crystal/codegen/cache_dir"
require "./crystal/codegen/experimental"
require "./crystal/codegen/types"
require "./crystal/codegen/ast"
require "./crystal/formatter"
require "./crystal/codegen/owner_shape_sharing"
require "./crystal/codegen/stable_numbering"
require "./crystal/codegen/llvm_id"
require "./crystal/infer_reuse/source_record"
require "./crystal/infer_reuse/file_edit"
require "./crystal/infer_reuse/method_listing"
require "./crystal/macros"
# Semantic MUST be required before `macros/*` (see BREAK A-1 in patches.cr).
require "./crystal/semantic"
require "./crystal/macros/*"
require "./crystal/frontend/type_layout"
require "./crystal/frontend/patches"
require "./crystal/frontend/target_profile"
require "./crystal/frontend/memory_limit"
require "./crystal/frontend/ast_depth"
require "./crystal/frontend/incremental_session"

Log.setup_from_env(default_level: :warn, default_sources: "crystal.*")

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

    @@session = FrontendIncrementalSession.new

    # Reads a `FrontendCheckRequest` JSON payload from *request_path*, runs
    # `FrontendIncrementalSession#check`, writes the `FrontendCheckResponse` JSON
    # to *response_path*, and returns `response.exit_code` (`0`, `1`, or `2`).
    def self.check_from_files(
      request_path : String = REQUEST_PATH,
      response_path : String = RESPONSE_PATH,
    ) : Int32
      request = FrontendCheckRequest.from_json(File.read(request_path))
      response = @@session.check(request)
      File.write(response_path, response.to_json)
      response.exit_code
    rescue ex : JSON::Error | IO::Error | Crystal::Error | ::ECR::Lexer::SyntaxException | OverflowError | ArgumentError
      fallback = FrontendCheckResponse.new(
        status: "error",
        mode: "reactor_fault",
        list_of_diagnostics: [
          FrontendDiagnostic.new(message: "#{ex.class}: #{ex.message}"),
        ],
      )
      begin
        File.write(response_path, fallback.to_json)
      rescue IO::Error
        # Response path is unwritable; exit_code communicates failure to host.
      end
      FrontendCheckResponse::EXIT_ERROR
    end

    # Clears any retained typed program in the reactor's `FrontendIncrementalSession`
    # so the next `check_from_files` call performs a cold full check.
    def self.reset_session : Nil
      @@session.reset
    end
  end
end

{% if flag?(:without_main) %}
  fun crystal_frontend_check : Int32
    Crystal::FrontendReactor.check_from_files
  end

  fun crystal_frontend_reset : Nil
    Crystal::FrontendReactor.reset_session
  end
{% end %}
