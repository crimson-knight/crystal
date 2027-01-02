#!/usr/bin/env ruby
require "tmpdir"
require "open3"
require "rbconfig"
require "yaml"
require "stringio"
require_relative "../mac_push"

def check(ok, name)
  raise name unless ok
end

client=Object.new
response=Net::HTTPOK.new("1.1","200","OK")
response.define_singleton_method(:body) { '{"workflow_runs":[]}' }
client.define_singleton_method(:get_response) do |uri|
  check(uri.to_s=="https://api.github.com/repos/crimson-knight/crystal/actions/workflows/fork-ci.yml/runs?branch=incremental-compilation&per_page=100","public endpoint")
  response
end
check(MacPush.request(MacPush::RUNS,client)=={"workflow_runs"=>[]},"run listing")
response=Net::HTTPForbidden.new("1.1","403","Forbidden")
response.define_singleton_method(:body) { '{"workflow_runs":[]}' }
begin
  MacPush.request(MacPush::RUNS,client)
  check(false,"failed lookup accepted")
rescue IOError => e
  check(e.message=="GitHub returned 403","response status")
end
puts "ok   public read and rejected response"

# A first push, a pending descendant and a previously verified branch run.
# The two run-list reads straddle the comparison, so they can race.
class PushFixture
  attr_reader :env, :prior, :current, :latest, :compare, :runs, :jobs, :calls, :page
  attr_accessor :on_final, :on_compare, :now, :failure
  def initialize(folder)
    @now = Time.utc(2026,12,26,14)
    @calls = []
    @prior, @current, @latest = [4, 5, 6].map do |n|
      {
        "id"=>100+n, "run_number"=>n, "run_attempt"=>1, "head_sha"=>n.to_s*40,
        "path"=>".github/workflows/fork-ci.yml", "event"=>"push", "head_branch"=>"incremental-compilation",
        "repository"=>{"full_name"=>"crimson-knight/crystal"},
        "head_repository"=>{"full_name"=>"crimson-knight/crystal"},
        "status"=>"in_progress", "conclusion"=>nil, "updated_at"=>(@now-1).iso8601
      }
    end
    @prior.update("status"=>"completed","conclusion"=>"success")
    @latest["status"]="pending"
    @runs = [@latest,@current,@prior]
    @env = {"GITHUB_RUN_ID"=>"105","GITHUB_RUN_NUMBER"=>"5","GITHUB_RUN_ATTEMPT"=>"1",
            "GITHUB_SHA"=>"5"*40,"GITHUB_EVENT_NAME"=>"push","GITHUB_REPOSITORY"=>"crimson-knight/crystal",
            "GITHUB_REF"=>"refs/heads/incremental-compilation","GITHUB_STEP_SUMMARY"=>"#{folder}/summary",
            "GITHUB_OUTPUT"=>"#{folder}/output"}
    @jobs = MacPush::MAC.map do |name|
      {"name"=>name,"status"=>"completed","conclusion"=>"success","head_sha"=>"4"*40,
       "run_id"=>104,"runner_id"=>1,"started_at"=>(@now-90).iso8601}
    end
    @page = {"total_count"=>@jobs.size,"jobs"=>@jobs}
    @compare = {"base_commit"=>{"sha"=>"5"*40},"merge_base_commit"=>{"sha"=>"5"*40},
                "status"=>"ahead","ahead_by"=>1,"behind_by"=>0,"commits"=>[{"sha"=>"6"*40}]}
  end

  def age(seconds)
    @jobs.each { |j| j["started_at"]=(@now-seconds).iso8601 }
  end

  def live
    @prior.update("status"=>"in_progress","conclusion"=>nil)
    @jobs.first.update("status"=>"in_progress","conclusion"=>nil)
    @jobs.last.update("status"=>"queued","conclusion"=>nil,"runner_id"=>nil,"started_at"=>nil)
  end

  def fetch(path)
    @calls << path
    raise @failure if @failure
    reply = case path
    when "actions/workflows/fork-ci.yml/runs?branch=incremental-compilation&per_page=100"
      @on_final.call if @calls.count(path)>1 && @on_final
      {"workflow_runs"=>@runs}
    when "actions/runs/104/jobs?filter=latest&per_page=100"
      @page
    when "actions/runs/106/jobs?filter=latest&per_page=100"
      {"total_count"=>0,"jobs"=>[]}
    when "actions/runs/103/jobs?filter=latest&per_page=100"
      other = @jobs.map { |j| j.merge("run_id"=>103,"head_sha"=>"3"*40,"conclusion"=>"success") }
      {"total_count"=>other.size,"jobs"=>other}
    when "compare/#{"5"*40}...incremental-compilation"
      @on_compare.call if @on_compare
      @compare
    else
      # Recorded for the assertion outside the fail-safe API boundary.
      @calls << :unknown
      raise IOError
    end
    JSON.parse(JSON.generate(reply))
  end
end

def trial(name, result=:keep)
  Dir.mktmpdir("push-") do |folder|
    f = PushFixture.new(folder)
    yield f if block_given?
    old_out, old_err = $stdout, $stderr
    begin
      $stdout = StringIO.new
      $stderr = StringIO.new
      MacPush.new(f.env, f.method(:fetch), -> { f.now }).perform
      error = $stderr.string
    ensure
      $stdout, $stderr = old_out, old_err
    end
    output = File.file?("#{folder}/output") ? File.read("#{folder}/output") : ""
    summary = File.file?("#{folder}/summary") ? File.read("#{folder}/summary") : ""
    check(!f.calls.include?(:unknown),"#{name}: unexpected path #{f.calls}")
    check(output==(result==:skip ? "superseded=1\n" : ""),"#{name}: output #{output.inspect} #{error}")
    if result==:skip
      check(summary.lines.size==1 && summary.include?("6"*40) && summary.include?("run 106") &&
            summary.include?("Linux coverage") && summary.include?("no Mac release proof"),"#{name}: summary")
      check(f.calls.count(MacPush::RUNS)==2,"#{name}: both snapshots")
    else
      check(summary.empty?,"#{name}: misleading skip summary")
      check(f.calls.empty?,"#{name}: read for unrelated event") if result==:local
    end
  end
  puts "ok   #{name}"
end

trial("Default push",:skip)
{
  "GITHUB_EVENT_NAME"=>%w[pull_request workflow_dispatch schedule], "GITHUB_RUN_ATTEMPT"=>["2","0"],
  "GITHUB_REF"=>%w[refs/tags/v1.22.3-incremental-1 refs/heads/other refs/heads/Incremental-compilation],
  "GITHUB_REPOSITORY"=>["elsewhere/crystal"], "GITHUB_SHA"=>["5"*39,"5"*41,"x"*40]
}.each do |key,values|
  (values+["",nil]).each { |v| trial("event #{key} #{v.inspect}",:local) { |f| f.env[key]=v } }
end
%w[GITHUB_RUN_ID GITHUB_RUN_NUMBER].each do |key|
  ["",nil,"6"].each { |v| trial("identity #{key} #{v.inspect}") { |f| f.env[key]=v } }
end

%w[queued in_progress pending].each { |s| trial("Replacement #{s}",:skip) { |f| f.latest["status"]=s } }
trial("latest push") { |f| f.runs.delete(f.latest) }
trial("missing current") { |f| f.runs.delete(f.current) }
trial("duplicate current") { |f| f.runs << f.current }
trial("duplicate replacement") { |f| f.runs << f.latest }
trial("another active run between pushes",:skip) do |f|
  f.latest["run_number"]=7
  f.runs.unshift(f.latest.merge("run_number"=>6,"id"=>103,"head_sha"=>"3"*40,"status"=>"queued"))
end
trial("duplicate witness") { |f| f.runs << f.prior }
trial("malformed listing") { |f| f.runs << nil }
trial("candidate missing identity") { |f| f.latest.delete("id") }
trial("invalid run number") { |f| f.latest["run_number"]="6" }
trial("fractional run number") { |f| f.latest["run_number"]=6.5 }
trial("wrong current SHA") { |f| f.current["head_sha"]="b"*40 }
trial("wrong current number") { |f| f.current["run_number"]=4 }
trial("nongreen current result") { |f| f.current["conclusion"]="failure" }
trial("changed current attempt") { |f| f.current["run_attempt"]=2 }
trial("newer manual run",:skip) { |f| f.runs.unshift(f.latest.merge("event"=>"workflow_dispatch","id"=>107,"run_number"=>7)) }
trial("another run after candidate") { |f| f.runs.unshift(f.latest.merge("run_number"=>7,"id"=>107,"head_sha"=>"7"*40)) }
{
 "status"=>["completed","cancelled","waiting",nil],"conclusion"=>["failure","cancelled","success"],
 "event"=>["pull_request","workflow_dispatch",nil],"head_sha"=>["5"*40,"a"*39,"a"*41,"x"*40,nil],
 "head_branch"=>["other",nil],"repository"=>[{},nil],"head_repository"=>[{},nil],
 "run_attempt"=>[2,nil],"run_number"=>[4,5,nil],"path"=>["other.yml",nil],"id"=>[0,nil]
}.each do |key,values|
  values.each { |v| trial("replacement #{key}=#{v.inspect}") { |f| f.latest[key]=v } }
end
%w[status conclusion head_sha run_attempt].each do |key|
  trial("current #{key} absent") { |f| f.current.delete(key) }
end
trial("missing replacement conclusion") { |f| f.latest.delete("conclusion") }
trial("wrong current workflow state") { |f| f.current["status"]="completed" }
trial("Strict descendant",:skip) { |f| f.compare["commits"].unshift({"sha"=>"7"*40}); f.compare["ahead_by"]=2 }
%w[identical behind diverged].each { |s| trial("compare #{s}") { |f| f.compare["status"]=s } }
%w[status behind_by ahead_by merge_base_commit base_commit commits].each do |k|
  trial("missing compare #{k}") { |f| f.compare.delete(k) }
end
trial("zero lead") { |f| f.compare["ahead_by"]=0 }
trial("one behind") { |f| f.compare["behind_by"]=1 }
trial("another base") { |f| f.compare["base_commit"]["sha"]="a"*40 }
trial("another merge base") { |f| f.compare["merge_base_commit"]["sha"]="a"*40 }
trial("non-tip ancestor") { |f| f.compare["commits"] << {"sha"=>"7"*40} }
trial("no history") { |f| f.compare["commits"]=[] }

trial("Full Mac run missing") { |f| f.runs.delete(f.prior) }
trial("green manual proof",:skip) { |f| f.prior["event"]="workflow_dispatch" }
trial("running assigned with queued neighbor",:skip) { |f| f.live }
trial("running without active job") { |f| f.prior.update("status"=>"in_progress","conclusion"=>nil) }
trial("queued only") { |f| f.live; f.jobs.each { |j| j.update("status"=>"queued","conclusion"=>nil) } }
trial("running on another branch") { |f| f.live; f.prior["head_branch"]="other" }
trial("unknown branch run") { |f| f.prior["event"]="pull_request" }
trial("failed branch") { |f| f.prior["conclusion"]="failure" }
trial("skipped prior cannot refresh the clock") { |f| f.jobs.each { |j| j["conclusion"]="skipped" } }
trial("older complete proof behind a skipped run",:skip) do |f|
  f.runs.push(f.prior.merge("run_number"=>3,"id"=>103,"head_sha"=>"3"*40))
  f.jobs.last["conclusion"]="skipped"
end
trial("truncated page") { |f| f.page["total_count"]+=1 }
trial("missing record") { |f| f.jobs.pop; f.page["total_count"]-=1 }
trial("unavailable roster") { |f| f.page["jobs"]=nil }
trial("malformed job") { |f| f.jobs << nil; f.page["total_count"]+=1 }
trial("duplicate record") { |f| f.jobs[-1]=f.jobs.first }
trial("extra Mac job") { |f| f.jobs << f.jobs.first.merge("name"=>"macOS arm64 (extra)"); f.page["total_count"]+=1 }
trial("unrelated Linux job",:skip) { |f| f.jobs << {"name"=>"Linux"}; f.page["total_count"]+=1 }
{"status"=>["cancelled","in_progress","queued",nil],"conclusion"=>["failure","cancelled","skipped",nil],
 "runner_id"=>[0,nil],"started_at"=>[nil,"bad","2026-12-26T13:00:00"],"head_sha"=>["e"*40,nil],"run_id"=>[103,nil]}.each do |key,values|
  values.each { |v| trial("job #{key}=#{v.inspect}") { |f| f.jobs.last[key]=v } }
end
trial("running marked finished") { |f| f.live; f.jobs.first["conclusion"]="success" }
trial("queued marked finished") { |f| f.live; f.jobs.last["conclusion"]="success" }

[0,43140,43199].each { |age| trial("Freshness #{age}s",:skip) { |f| f.age(age) } }
[-1,43200,43201,43260].each { |age| trial("age #{age}s") { |f| f.age(age) } }
trial("first Mac start controls age",:keep) { |f| f.jobs.last["started_at"]=(f.now-43200).iso8601 }
trial("stale proof during observation") { |f| f.age(43199); f.on_final=-> { f.now+=1 } }
trial("clock before the verified start") { |f| f.on_final=-> { f.now-=91 } }
trial("oldest job dated in future") { |f| f.jobs.first["started_at"]=(f.now+1).iso8601 }
trial("future completion") { |f| f.prior["updated_at"]=(f.now+1).iso8601 }
trial("non-UTC job timestamp") { |f| f.jobs.first["started_at"]="2026-12-26T08:59:12-05:00" }
trial("missing completion") { |f| f.prior.delete("updated_at") }
trial("completed one second before the edge",:skip) { |f| f.age(43199); f.prior["updated_at"]=(f.now-43199).iso8601 }
trial("previously finished outside window") { |f| f.prior["updated_at"]=(f.now-43200).iso8601 }
trial("Latest arrival") { |f| f.on_final=-> { f.runs << f.latest.merge("id"=>107,"run_number"=>7,"head_sha"=>"7"*40) } }
trial("replacement canceled") { |f| f.on_final=-> { f.latest["status"]="completed" } }
trial("replacement identity changed") { |f| f.on_final=-> { f.latest["id"]=108 } }
trial("replacement SHA changed") { |f| f.on_final=-> { f.latest["head_sha"]="2"*40 } }
trial("manual neighbor",:skip) { |f| f.on_final=-> { f.runs.unshift(f.latest.merge("id"=>109,"run_number"=>9,"event"=>"workflow_dispatch")) } }
trial("witness changed") { |f| f.on_final=-> { f.prior["status"]="cancelled" } }
trial("witness left the results") { |f| f.on_final=-> { f.runs.delete(f.prior) } }
trial("live proof lost") { |f| f.live; f.on_final=-> { f.jobs.first["status"]="completed" } }
trial("moved while comparing") { |f| f.on_compare=-> { f.compare["commits"]=[{"sha"=>"1"*40}] } }
[IOError, Timeout::Error, JSON::ParserError].each { |err| trial("unavailable #{err}") { |f| f.failure=err } }
trial("Summary and release") { |f| f.env.delete("GITHUB_STEP_SUMMARY") }
trial("unwritable summary") { |f| f.env["GITHUB_STEP_SUMMARY"]=File.dirname(f.env["GITHUB_STEP_SUMMARY"]) }
trial("missing output file") { |f| f.env.delete("GITHUB_OUTPUT") }
trial("unwritable output file") { |f| f.env["GITHUB_OUTPUT"]=File.dirname(f.env["GITHUB_OUTPUT"]) }

# Run the workflow's command in a child with only the clock and HTTP
# transport replaced. Both command files belong to this one invocation.
def command_trial(name, age, result, fault = nil)
  Dir.mktmpdir("push-cli-") do |folder|
    f = PushFixture.new(folder)
    f.age(age)
    case fault
    when :rerun then f.env["GITHUB_RUN_ATTEMPT"] = "2"
    when :absent then f.runs.delete(f.prior)
    when :missing_output then f.env.delete("GITHUB_OUTPUT")
    when :missing_summary then f.env.delete("GITHUB_STEP_SUMMARY")
    when :broken_output then f.env["GITHUB_OUTPUT"] = folder
    when :broken_summary then f.env["GITHUB_STEP_SUMMARY"] = folder
    end
    paths = [MacPush::RUNS, "actions/runs/104/jobs?filter=latest&per_page=100",
             "compare/#{"5"*40}...incremental-compilation"]
    f.env["REPLIES"] = JSON.generate(paths.to_h { |path| [path, f.fetch(path)] })
    f.env["NOW_UTC"] = f.now.to_i.to_s
    transport = File.join(folder, "transport.rb")
    File.write(transport, <<~'RUBY')
      require "net/http"
      require "json"
      now = Time.at(Integer(ENV.fetch("NOW_UTC"))).utc
      Time.define_singleton_method(:now) { now }
      replies = JSON.parse(ENV.fetch("REPLIES"))
      Net::HTTP.define_singleton_method(:get_response) do |uri|
        path = uri.request_uri.delete_prefix("/repos/crimson-knight/crystal/")
        body = JSON.generate(replies.fetch(path))
        reply = Net::HTTPOK.new("1.1", "200", "OK")
        reply.define_singleton_method(:body) { body }
        reply
      end
    RUBY
    command = File.expand_path("../mac_push.rb", __dir__)
    out, err, status = Open3.capture3(f.env, RbConfig.ruby, "--disable-gems", "-r", transport,
                                       command, unsetenv_others: true)
    read = ->(path) { File.file?(path) ? File.read(path) : "" }
    output = read.call("#{folder}/output")
    summary = read.call("#{folder}/summary")
    error = case fault
            when :missing_output, :missing_summary then "KeyError"
            when :broken_output, :broken_summary then "Errno::EISDIR"
            end
    warning = error ? "Incomplete Mac scheduling evidence (#{error}). Keeping the full Mac suite.\n" : ""
    check(status.success? && err == warning, "#{name}: command status #{status} #{err}")
    check(output == (result == :skip ? "superseded=1\n" : ""), "#{name}: command output")
    check(out == summary, "#{name}: command announcement")
    if result == :skip
      check(summary.lines.one? && summary.include?("6" * 40) && summary.include?("run 106"),
            "#{name}: command replacement")
    else
      check(summary.empty?, "#{name}: command claimed a skip")
    end
  end
  puts "ok   #{name}"
end

command_trial("Command", 43_199, :skip)
command_trial("Command at 12 hours", 43_200, :keep)
command_trial("Output delivery", 43_199, :keep, :missing_output)
command_trial("Summary delivery", 43_199, :keep, :missing_summary)
command_trial("Output is a directory", 43_199, :keep, :broken_output)
command_trial("Summary is a directory", 43_199, :keep, :broken_summary)
command_trial("Command with missing evidence", 43_199, :keep, :absent)
command_trial("Command on rerun", 43_199, :keep, :rerun)

# Exercise the workflow's expression text with fixture results. Accept
# only the operators and names used here, leaving GitHub syntax to actionlint.
class Rule
  def initialize(input, values)
    @data=values.merge("true"=>true,"false"=>false)
    expr=input.sub(/\A\$\{\{\s*/,"").sub(/\s*\}\}\z/,"")
    @tokens=expr.scan(/cancelled\(\)|'[^']*'|[\w.-]+|==|&&|\|\||[!()]/)
    check(@tokens.join.gsub(/\s/,"")==expr.gsub(/\s/,""),"unknown syntax: #{expr}")
  end
  def result
    value=disjunction
    check(@tokens.empty?,"unread expression")
    value
  end
  def take(token)
    @tokens.shift if @tokens.first==token
  end
  def disjunction
    value=conjunction
    while take("||")
      rhs=conjunction
      value=rhs if !value || value==""
    end
    value
  end
  def conjunction
    value=term
    while take("&&")
      rhs=term
      value=rhs if value && value!=""
    end
    value
  end
  def term
    return !term if take("!")
    if take("(")
      value=disjunction
      check(take(")"),"unclosed expression")
      return value
    end
    token=@tokens.shift
    value=token.start_with?("'") ? token[1...-1] : @data.fetch(token)
    take("==") ? value==term : value
  end
end

root=File.expand_path("../..",__dir__)
config=YAML.safe_load(File.read("#{root}/.github/workflows/fork-ci.yml"),aliases:true)
jobs=config.fetch("jobs")
earlier=jobs.fetch("newer-push")
build=jobs.fetch("macos-build")
parts=jobs.fetch("macos")
compiler=jobs.fetch("macos-compiler")
choice=jobs.fetch("macos-decision")
coverage=jobs.fetch("spec-slice-coverage")
summary=coverage.fetch("steps").last.fetch("env").fetch("MACOS_DECISION")
inputs=%w[linux wasm32-simd llvm15-simd macos-decision macos-runner]
check(config["permissions"]=={} && !earlier.key?("permissions"),"workflow permissions")
check(earlier["needs"].sort==inputs.sort,"push check follows Linux")
check(build["needs"].sort==(inputs+["newer-push"]).sort,"Mac build dependencies")
check(earlier.dig("outputs","superseded")=='${{ steps.check.outputs.superseded }}' &&
      earlier["steps"].any? { |s| s["id"]=="check" && s["run"]=="ruby scripts/mac_push.rb" },"push output")
check(earlier["timeout-minutes"]==5 && earlier["runs-on"]=="ubuntu-24.04","push budget")
check(earlier["steps"].first.dig("with","persist-credentials")==false,"checkout credentials")
check(choice.dig("outputs","decision")=='${{ steps.choose.outputs.decision }}' &&
      choice["steps"].first.dig("with","fetch-depth")==0,"decision signal and full history")
check(choice["steps"].any? { |s| s["run"]=="ruby scripts/test/mac_push_test.rb" },"exercise the scheduler")
# The Linux and coverage guards share the same positive prose evidence.
# A push always reaches coverage, even when its replacement skipped the Mac.
linux_guard=jobs.fetch("linux-build").fetch("if")
fallback=linux_guard.delete_prefix('${{ !cancelled() && (').delete_suffix(') }}')
required=%w[linux wasm32-simd llvm15-simd]
passed=required.map { |n| "needs.#{n}.result == 'success'" }.join(" && ")
live="github.event_name != 'pull_request' || !cancelled() || (#{passed})"
check(coverage.fetch("if")=="always() && (#{live}) && (#{fallback})" &&
      coverage.fetch("needs")==required+%w[macos-decision newer-push macos-build macos macos-compiler],
      "coverage after replacement")
check(coverage.fetch("steps").last.dig("env","LINUX_ARCHES")=='${{ needs.macos-decision.outputs.linux_arches }}',
      "Linux architecture selection survives replacement")
check(choice.dig("outputs","linux_arches")=='${{ steps.choose.outputs.linux_arches }}',"Linux output")
check(choice.fetch("steps").any? { |s| s["run"]=="ruby scripts/test/macos_toolchain_test.rb" },"prepared tools stay checked")
check([build,parts,compiler].all? { |job| job["timeout-minutes"]==100 },"Mac budgets")
check(parts["needs"].include?("macos-build") && compiler["needs"].include?("macos-build"),"parts wait for build")
check(config.dig("concurrency","group")==%q(${{ github.workflow }}-${{ github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/incremental-compilation' && format('manual-{0}', github.run_id) || github.ref }}),"manual run separated from default push")
check(config.dig("concurrency","cancel-in-progress")==%q(${{ github.ref != 'refs/heads/incremental-compilation' && !startsWith(github.ref, 'refs/tags/') }}),"running default push preserved")
roster=[build["name"]]
[parts,compiler].each do |job|
  job.dig("strategy","matrix","part").each do |name|
    title=job.fetch("name")
    roster << (title.include?('${{ matrix.part }}') ? title.sub('${{ matrix.part }}',name) : "#{title} (#{name})")
  end
end
gate=File.read("#{root}/scripts/check_release_macos_gate.sh")
listed=gate[/^readonly -a MACOS_JOBS=\(\n(.*?)^\)/m,1].scan(/"([^"]+)"/).flatten
check(MacPush::MAC==roster.sort && listed.sort==roster.sort,"full release roster")

values=inputs.each_with_object({}) { |n,v| v["needs.#{n}.result"]="success" }
values.update("github.repository"=>"crimson-knight/crystal","github.event_name"=>"push",
 "github.ref"=>"refs/heads/incremental-compilation","github.run_attempt"=>"1",
 "needs.macos-decision.outputs.decision"=>"run","needs.newer-push.result"=>"success",
 "needs.newer-push.outputs.superseded"=>"1","needs.macos-build.result"=>"skipped",
 "needs.macos.result"=>"skipped","needs.macos-compiler.result"=>"skipped","cancelled()"=>false)
assert_rule=lambda do |what,change,active,launch,report|
  v=values.merge(change)
  check(Rule.new(earlier.fetch("if"),v).result==active,"#{what} push eligibility")
  check(Rule.new(build.fetch("if"),v).result==launch,"#{what} build")
  check(Rule.new(summary,v).result==report,"#{what} coverage")
end
assert_rule.call("Mac scheduling",{},true,false,"skip")
{
 "github.event_name"=>["workflow_dispatch","pull_request","schedule"],
 "github.ref"=>["refs/tags/v1.22.3-incremental-1","refs/heads/other"],
 "github.run_attempt"=>["2",""], "github.repository"=>["other/crystal"]
}.each do |name,alternatives|
  alternatives.each { |v| assert_rule.call(v,{name=>v},false,true,"run") }
end
["skipped","failure","", "cancelled"].each do |s|
  assert_rule.call("decision #{s}",{"needs.newer-push.result"=>s},true,true,"run")
end
["","0","true","2"].each do |v|
  assert_rule.call("signal #{v}",{"needs.newer-push.outputs.superseded"=>v},true,true,"run")
end
%w[macos-build macos macos-compiler].each do |name|
  %w[success failure cancelled].each do |v|
    assert_rule.call("#{name} #{v}",{"needs.#{name}.result"=>v},true,false,"run")
  end
end
assert_rule.call("PR file skip",{"github.event_name"=>"pull_request","needs.macos-decision.outputs.decision"=>"skip",
                                 "needs.newer-push.result"=>"skipped"},false,false,"skip")
assert_rule.call("absent decision",{"needs.macos-decision.outputs.decision"=>""},false,false,"")
# GitHub also requires success() for the job without a status function.
# Unlike the implicit condition, the Mac build must allow a skipped check.
inputs.each do |n|
  %w[failure skipped cancelled].each do |s|
    v=values.merge("needs.#{n}.result"=>s,"needs.newer-push.result"=>"skipped")
    check(!Rule.new(build.fetch("if"),v).result,"#{n} #{s} still reached a Mac")
  end
end
v=values.merge("cancelled()"=>true,"needs.newer-push.result"=>"skipped")
check(!Rule.new(build.fetch("if"),v).result,"canceled run started a Mac")
[parts,compiler].each do |job|
  %w[skipped success failure cancelled].product([false,true],["run","skip",""]).each do |result,cancel,choice|
    v=values.merge("needs.macos-build.result"=>result,"cancelled()"=>cancel,"needs.macos-decision.outputs.decision"=>choice)
    check(Rule.new(job.fetch("if"),v).result==(result=="success" && !cancel && choice=="run"),"parts after #{result}")
  end
end
puts "ok   Mac scheduling, runner dependencies, coverage and release roster"

# A live witness can change between the two reads. Hold five jobs fixed
# (including one running job) and vary every order of the remaining four.
class MacRosterStates
  def initialize(folder)
    @folder = folder
  end

  def changes(items)
    positions = items.each_index.to_a
    missing = [0,1,2,3] - items.map { |value| value & 3 }
    missing.each do |id|
      (0..items.size).each { |i| yield :add, items.dup.insert(i,id) }
    end
    positions.each do |i|
      rest = items.dup
      old = rest.delete_at(i)
      yield :remove, rest
      yield :replace, rest.dup.insert(i,old ^ 4)
      yield :rename, rest.dup.insert(i,old ^ 8)
      yield :move, rest.dup.insert(i,old ^ 16)
      missing.each { |id| yield :replace, rest.dup.insert(i,id) }
    end
    items.permutation { |order| yield :reorder, order if order != items }
  end

  def roster(original,items)
    middle = items.map do |key|
      job = original.fetch(1 + (key & 3)).dup
      job["conclusion"] = "failure" if key & 4 != 0
      job["name"] += " renamed" if key & 8 != 0
      job["run_id"] = 103 if key & 16 != 0
      job
    end
    [original.first] + middle + original.drop(5)
  end

  def check_pair(first, last, age = 90, advance = 0, updated = -1)
    f = PushFixture.new(@folder)
    f.age(age)
    f.live
    original = f.jobs.dup
    f.prior["updated_at"] = (f.now+updated).iso8601
    apply = lambda do |items|
      f.jobs.replace(roster(original,items))
      f.page["total_count"] = f.jobs.size
    end
    apply.call(first)
    f.on_final = -> { apply.call(last); f.now += advance }
    summary, output = f.env.values_at("GITHUB_STEP_SUMMARY", "GITHUB_OUTPUT")
    [summary, output].each { |file| File.unlink(file) if File.file?(file) }
    MacPush.new(f.env,f.method(:fetch),-> { f.now }).perform
    check(!f.calls.include?(:unknown),"unexpected API call")
    skip = File.file?(output) && File.read(output) == "superseded=1\n"
    check(skip == File.file?(summary),"summary and decision differ")
    if skip
      check(f.calls.count("actions/runs/104/jobs?filter=latest&per_page=100") == 2,"stale live assignment")
      check(File.read(summary).include?("Branch run 104"),"other proof")
    end
    skip
  end

  def perform
    all = [0,1,2,3]
    check(!check_pair(all,all,90,0,1),"used a future update")
    check(check_pair(all,all,0),"age zero")
    check(check_pair(all,all,43_199),"last fresh instant")
    check(!check_pair(all,all,43_199,1),"became stale while checking")
    check(!check_pair(all,all,43_200),"expired before checking")
    check(check_pair(all,all),"restored live assignment")
    starts = (0..4).flat_map { |n| all.permutation(n).to_a }
    edits, pairs, edges = Hash.new(0), Hash.new(0), {}
    starts.each do |before|
      starts.each { |after| edges[[before,after]] = true }
      changes(before) do |kind, during|
        edits[kind] += 1
        edges[[before,during]] = edges[[during,during]] = true
        changes(during) do |next_kind, after|
          pairs[[kind,next_kind]] += 1
          edges[[before,after]] = edges[[during,after]] = edges[[after,after]] = edges[[after,before]] = true
        end
      end
    end
    check(starts.size == 65 && edits.size == 6 && pairs.size == 36,"incomplete roster edits")
    fresh = {}
    edges.each_key do |a,b|
      [a,b].each do |state|
        next if fresh.key?(state)
        fresh[state] = check_pair(state,state)
        check(fresh[state] == (state.sort == all),"wrong fresh roster: #{state}")
      end
    end
    skips = 0
    edges.each_key do |a,b|
      actual = check_pair(a,b)
      check(actual == (fresh.fetch(a) && fresh.fetch(b)),"stale witness #{a} to #{b}")
      skips += 1 if actual
    end
    "65 ordered starts, #{edits.values.sum} single changes, #{pairs.values.sum} pairs, #{pairs.size} kinds, " \
      "#{fresh.size} fresh decisions, #{edges.size} transitions, #{skips} skips"
  end
end

Dir.mktmpdir("rosters-") do |folder|
  previous = $stdout
  begin
    $stdout = File.open(File::NULL,"w")
    result = MacRosterStates.new(folder).perform
  ensure
    $stdout.close
    $stdout = previous
  end
  puts "ok   #{result}"
end
