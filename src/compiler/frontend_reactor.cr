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
require "./crystal/frontend/frontend_reactor"

{% if flag?(:without_main) %}
  fun crystal_frontend_check : UInt32
    Crystal::FrontendReactor.check_from_files.to_u32
  end

  # The host can finish a warm check in one call, or start with a fresh
  # instance before cold work. 0..2 are completed responses.
  # 3 requests a cold pass. 4 + n confirms n retyped definitions.
  fun crystal_frontend_try_warm : UInt64
    Crystal::FrontendReactor.check_from_files(pause_before_full: true).to_u64
rescue request : Crystal::FrontendIncrementalSession::ColdPassRequired
  if count = request.retyped
    4_u64 + count
  else
    3_u64
  end
  end

  # Finishes semantic confirmation using the same request in a fresh heap.
  fun crystal_frontend_confirm(count : UInt32) : UInt32
    Crystal::FrontendReactor.check_from_files(confirming: count).to_u32
  end

  # Discards the typed program and cap. The next check starts cold.
  fun crystal_frontend_reset : Nil
    Crystal::FrontendReactor.reset_session
  end
{% end %}
