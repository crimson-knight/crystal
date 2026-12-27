# crystal: strict

{% raise "this fixture exercises the LLVM-free session" unless flag?(:without_llvm) %}

# Keep the semantic and macro requires in frontend_main.cr order.
require "log"
require "json"
require "compiler/crystal/annotatable"
require "compiler/crystal/config"
require "compiler/crystal/error"
require "compiler/crystal/exception"
require "compiler/crystal/util"
require "compiler/crystal/warnings"
require "compiler/crystal/gc_tuning"
require "compiler/crystal/progress_tracker"
require "compiler/crystal/crystal_path"
require "compiler/crystal/syntax"
require "compiler/crystal/types"
require "compiler/crystal/program"
require "compiler/crystal/codegen/link"
require "compiler/crystal/codegen/cache_dir"
require "compiler/crystal/codegen/experimental"
require "compiler/crystal/codegen/types"
require "compiler/crystal/codegen/ast"
require "compiler/crystal/formatter"
require "compiler/crystal/codegen/owner_shape_sharing"
require "compiler/crystal/codegen/stable_numbering"
require "compiler/crystal/codegen/llvm_id"
require "compiler/crystal/infer_reuse/source_record"
require "compiler/crystal/infer_reuse/file_edit"
require "compiler/crystal/infer_reuse/method_listing"
require "compiler/crystal/macros"
require "compiler/crystal/semantic"
require "compiler/crystal/macros/*"
require "compiler/crystal/frontend/ast_depth"
require "compiler/crystal/frontend/type_layout"
require "compiler/crystal/frontend/patches"
require "compiler/crystal/frontend/target_profile"
require "compiler/crystal/frontend/memory_limit"
require "compiler/crystal/frontend/frontend_incremental_session"

# The CLI spec runs this fixture in its own temporary standard library.
session = Crystal::FrontendIncrementalSession.new
request = Crystal::FrontendCheckRequest.new(entry_filename: File.expand_path("main.cr"), prelude: "empty")
template = File.expand_path("view.ecr")

{template, File.expand_path("prelude.cr"), File.expand_path("ecr/process.cr")}.each do |path|
  STDOUT.puts session.check(request).to_json
  kept = session.@kept_state || raise "the ECR check must retain its program"
  attempts = kept.program.frontend_observations
  STDOUT.puts session.check(request).to_json
  unless attempts == kept.program.frontend_observations
    raise "an unchanged template must reuse its recorded helper output"
  end

  saved = "#{path}.saved"
  File.rename(path, saved)
  begin
    File.write(path, "<% 2 %>") if path == template
    STDOUT.puts session.check(request).to_json
    raise "a refused ECR check must retire its program" if session.@kept_state
  ensure
    File.rename(saved, path)
  end
end
STDOUT.puts session.check(request).to_json
STDOUT.puts session.check(request).to_json
