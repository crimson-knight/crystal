# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "open3"
require_relative "../mac_change_scope"

ROOT = File.expand_path("../..", __dir__)
SCRIPT = File.join(ROOT,"scripts/choose_macos_jobs.sh")
SOURCE = File.read(File.join(ROOT,MacChangeScope::WORKFLOW))
CONFIG = YAML.safe_load(SOURCE, aliases: true)
PATHS = CONFIG.fetch("env").fetch("NATIVE_BINDING_PATHS")
JOBS = CONFIG.fetch("jobs")
COUNTS = Hash.new(0)

def assert(ok, label)
  raise label unless ok
  COUNTS[:assertions] += 1
end

def git(*args)
  text, status = Open3.capture2("git","-c","user.name=fixture","-c","user.email=fixture@example.invalid",*args)
  raise "fixture Git failed: #{args.first}" unless status.success?
  text.strip
end

def revision(entries)
  entries.each do |file,content|
    FileUtils.mkdir_p(File.dirname(file))
    content ? File.binwrite(file,content) : File.unlink(file)
  end
  git("add","-A")
  git("commit","--quiet","--allow-empty","-m","fixture")
  git("rev-parse","HEAD")
end

def compare(label, base, head, choice, docs: false, reasons: [], event: "pull_request")
  output = File.join(Dir.pwd,".git","selection")
  File.write(output,"")
  env = {"BASE_SHA"=>base, "HEAD_SHA"=>head, "EVENT_NAME"=>event, "NATIVE_BINDING_PATHS"=>PATHS, "DOCS_ONLY_OUTPUT"=>output}
  out, err, status = Open3.capture3(env,SCRIPT)
  ok = status.success? && out == "#{choice}\n"
  info = File.readlines(output,chomp: true)
  ok &&= info.include?("docs_only=#{docs}") if event == "pull_request"
  ok &&= info.include?("check_docs=true") if docs
  ok &&= reasons.all? { |s| err.include?(s) }
  assert(ok,"#{label}: expected #{choice} and docs=#{docs}, got #{[out,info,err].inspect}")
  COUNTS[:histories] += 1
end

def check_edit(label, before, after, choice, **options)
  base = revision(before)
  head = revision(after)
  compare(label,base,head,choice,**options)
end

def code(label,before,after,choice,**options)
  path = "src/ordinary.cr"
  check_edit(label,{path=>before},{path=>after},choice,**options)
end

def workflow(label,source,choice,from=SOURCE)
  name=MacChangeScope::WORKFLOW
  assert(source != from,"unchanged fixture #{label}")
  check_edit(label,{name=>from},{name=>source},choice)
end

Dir.mktmpdir("mac-scope") do |folder|
  Dir.chdir(folder) do
    git("init","--quiet")
    macro = "a\n{% if flag?(:linux) %}\n  l\n{% else %}\n  {% if use_x %}\n    x\n  {% end %}\n{% end %}\nb\n"
    code("before macro",macro,"extra\n"+macro,"skip",reasons:["old - new 1: skip (outside OS branches)"])
    code("after macro",macro,macro+"extra\n","skip",reasons:["old - new 10: skip"])
    code("direct change",macro,macro.sub("linux","darwin"),"run",reasons:["old 2 new 2: run"])
    code("nested alternate body",macro,macro.sub("    x","    z"),"run",reasons:["old 6 new 6: run"])
    code("delete from base",macro,macro.sub("  l\n",""),"run",reasons:["old 3 new -: run (OS branch at old line 2)"])
    code("insert at head",macro,macro.sub("  l\n","  l\n  z\n"),"run",reasons:["old - new 4: run (OS branch at new line 2)"])
    code("removed closing line",macro,macro.sub("{% end %}\nb","b"),"run")
    broken = "a\n{% if flag?(:unix) %}\n  x\n"
    code("unclosed macro",broken,broken.sub("a\n","b\n"),"run",reasons:["uncertain structure"])
    code("lost flag but new C ABI",macro,"lib NewBinding\nend\n","run",reasons:["declares a C library"])
    code("older C ABI","lib OldBinding\nend\n",macro,"run",reasons:["declares a C library"])
    code("binding beside unchanged platform code",macro,macro+"lib Added\nend\n","run",reasons:["declares a C library"])
    inline = "x = {% if flag?(:darwin) %}1{% else %}2{% end %}\n"
    code("complete inline macro",inline,inline+"y\n","skip")
    multiline = "{% unless flag?(\n  :win32) %}\n  x\n{% end %}\n"
    code("continued macro",multiline,multiline.sub("  x","  y"),"run")
    code("continued macro outside",multiline,multiline+"y\n","skip")
    runtime = "if enabled\n  a\nelsif target.apple?\n  if inner\n    x\n  end\nelse\n  z\nend\ntail\n"
    code("prior arm",runtime,runtime.sub("  a","  b"),"run")
    code("runtime nested",runtime,runtime.sub("    x","    y"),"run")
    code("runtime else",runtime,runtime.sub("  z","  y"),"run")
    code("runtime outside",runtime,runtime.sub("tail","another"),"skip")
    code("runtime malformed",runtime.sub("  end"," end"),runtime.sub("tail","other"),"run",reasons:["uncertain structure"])
    modifier = "return file unless has_flag?(\"wasm32\") && file.valid?\n"
    code("postfix outside",modifier,modifier+"after\n","skip")
    code("postfix changed",modifier,modifier.sub("file.valid?","valid?"),"run")
    code("postfix call","emit(node) if target.macos?\n","emit(node) if target.macos?\ntail\n","skip")
    region = "if target.macos?\n  {% if option %}\n    use(x) if enabled\n  {% end %}\nend\n"
    code("runtime around macro",region,region.sub("use(x)","use(y)"),"run")
    code("after runtime around macro",region,region+"y\n","skip")
    option = "sep = {{ flag?(:win32) ? 1 : 0 }}\n"
    code("one-line macro value",option,option+"x\n","skip")
    code("changed macro value",option,option.sub("1","2"),"run")
    wrapped = "if {{ flag?(:linux) }}\n  a\nend\n"
    code("macro condition of runtime branch",wrapped,wrapped.sub("  a","  b"),"run")
    code("unterminated interpolation",option.sub("}}",""),option.sub("}}","")+"x\n","run",reasons:["uncertain structure"])
    skip = "{% skip_file if flag?(:openbsd) || (flag?(:win32) && flag?(:gnu)) %}\n"
    code("unchanged first line",skip+"a\n",skip+"b\n","skip")
    code("missing structure","guard = target.darwin?\n","guard = target.darwin?\nmore\n","run",reasons:["uncertain structure"])

    workflow("Linux job",SOURCE.sub('make std_spec threads=1','make std_spec threads=2'),"skip")
    workflow("wasm job",SOURCE.sub("wasm32 SIMD specs","SIMD proof"),"skip")
    workflow("shared checkout",SOURCE.sub("- &checkout\n", "- &checkout\n        id: current-checkout\n"),"run")
    workflow("Mac timeout",SOURCE.sub("&& 80 || 50","&& 81 || 50"),"run")
    workflow("shared env",SOURCE.sub("INCREMENTAL_SPEC_GROUP: >-","INCREMENTAL_SPEC_GROUP: >-\n    spec/new_spec.cr"),"run")
    workflow("shared permissions",SOURCE.sub("permissions: {}","permissions: {contents: read}"),"run")
    workflow("shared events",SOURCE.sub(/^  workflow_dispatch:$/,"  schedule: []"),"run")
    workflow("shared concurrency",SOURCE.sub("group: ","group: extra-"),"run")
    workflow("Mac runner",SOURCE.sub("name: Choose the macOS runner","name: Mac runner"),"run")
    workflow("comment","## heading\n"+SOURCE,"skip")
    workflow("broken YAML","jobs: [\n","run")
    workflow("duplicate name","jobs: {}\n"+SOURCE,"run")
    workflow("new workflow",SOURCE,"run","jobs: [\n")
    workflow("deleted workflow",nil,"run")
    compare("added workflow",git("rev-parse","HEAD"),revision(MacChangeScope::WORKFLOW => SOURCE),"run")
    alias_case = "jobs:\n  linux:\n    steps: &shared\n      - run: build\n  macos:\n    needs: [linux]\n    steps: *shared\n"
    workflow("alias from Linux",alias_case.sub("build","other"),"run",alias_case)
    producer = "jobs:\n  linux:\n    steps: []\n  prepare:\n    run: supply\n  macos:\n    needs: [linux, prepare]\n    run: test\n"
    workflow("producer",producer.sub("supply","other"),"run",producer)
    via_output = producer.sub("run: test","run: \x24{{ needs.linux.outputs.tool }}")
    workflow("uses output",via_output.sub("steps: []","steps: [{run: build}]"),"run",via_output)

    names = {"README.md"=>"README\n","LICENSE"=>"license\n","doc/big_num.md"=>"proof\n"}
    base = revision(names)
    head = revision(names.transform_values { |s| s+"prose\n" })
    compare("known docs",base,head,"skip",docs:true,reasons:names.keys.map { |n| "#{n.dump} old - new 2: skip (documentation)" })
    compare("push",base,head,"run",event:"push")
    compare("manual dispatch",base,head,"run",event:"workflow_dispatch")
    compare("empty",head,head,"skip")
    compare("mixed prose and portable source",base,revision("src/plain.cr"=>"ordinary\n"),"skip")
    compare("removal of an OS predicate",base,revision("src/ordinary.cr"=>"ordinary\n"),"run")
    skill = ".claude/skills/strict-crystal/SKILL.md"
    check_edit("documented skill",{skill=>"a\n"},{skill=>"b\n"},"skip",docs:true)
    image = "doc/brand/social-preview.png"
    check_edit("known preview image",{image=>"a\0b"},{image=>"a\0c"},"skip")
    template = ".github/ISSUE_TEMPLATE/task.yml"
    check_edit("issue form",{template=>"old\n"},{template=>"new\n"},"skip")
    formatter = "etc/lldb/crystal_formatters.py"
    check_edit("standalone debugger formatter",{formatter=>"old\n"},{formatter=>"new\n"},"skip")
    check_edit("unknown formatter",{"etc/other.py"=>"a\n"},{"etc/other.py"=>"b\n"},"run")
    check_edit("unrecognized data in source",{"src/x.odd"=>"a\n"},{"src/x.odd"=>"b\n"},"run")
    %w[WASM.md SEPARATION.md UNKNOWN.md unknown.xyz].each do |name|
      check_edit(name,{name=>"old\n"},{name=>"new\n"},"run")
    end
    check_edit("named sample",{"samples/cross_platform/README.md"=>"old\n"},{"samples/cross_platform/README.md"=>"new\n"},"run")
    check_edit("binary",{"README.md"=>"a\0b"},{"README.md"=>"a\0c"},"run",reasons:["no reliable text ranges"])
    check_edit("quoted filename",{"src/a\tb.cr"=>"a\n"},{"src/a\tb.cr"=>"b\n"},"run",reasons:["no reliable text ranges"])
    check_edit("mixed paths",names,names.merge("src/lib_c.cr"=>"x\n","README.md"=>"new\n"),"run",
               reasons:['"README.md" old 1 new 1: skip','"src/lib_c.cr" old - new 1: run (listed)'])
  end
end
# The selection must precede every independent build. A missing signal keeps
# the ordinary matrix, and an unsuccessful selector still reaches the gate.
%w[linux-build llvm15-simd wasm32-simd].each do |job|
  params = JOBS.fetch(job)
  assert(params.fetch("needs").include?("macos-decision"),"missing decision in #{job}")
  assert(params["if"] == "github.event_name != 'pull_request' || needs.macos-decision.outputs.docs_only != 'true'", "unsafe #{job} condition")
end
assert(JOBS.fetch("linux").fetch("needs").include?("linux-build"),"missing Linux build")
assert(JOBS.dig("spec-slice-coverage","if") == "always() && (github.event_name != 'pull_request' || needs.macos-decision.result != 'success' || needs.macos-decision.outputs.docs_only != 'true')","slice gate")
docs = JOBS.fetch("documentation")
assert(docs["needs"] == ["macos-decision"] && docs["if"] == "github.event_name == 'pull_request' && needs.macos-decision.outputs.check_docs == 'true'","documentation decision")
assert(docs["steps"].last["run"] == "scripts/build_fork_docs.sh","documentation invocation")
%w[docs_only check_docs].each do |name|
  assert(JOBS.dig("macos-decision","outputs",name) == "${{ steps.choose.outputs.#{name} }}","export #{name}")
end
assert(JOBS["macos-decision"]["steps"].last["run"].include?('DOCS_ONLY_OUTPUT="$GITHUB_OUTPUT"'),"preview outputs")
assert(JOBS["no-upstream-merge"]["if"] == "github.event_name == 'pull_request'", "keep upstream guard")
assert(!JOBS["macos-runner"].key?("if"),"runner choice")
puts "PASS #{COUNTS[:histories]} change histories, #{COUNTS[:assertions]} assertions"
