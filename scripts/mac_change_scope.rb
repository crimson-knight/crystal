# frozen_string_literal: true

require "open3"
require "yaml"

# The shell has already checked the path list, Mac exclusions, C declarations
# and the presence of platform flags. Only the flag-only cases need ranges.
module MacChangeScope
  class Unclear < StandardError; end
  module_function

  WORKFLOW = ".github/workflows/fork-ci.yml"
  # Paths read as documentation only, audited against the build and tests.
  # WASM.md, SEPARATION.md, upstream decisions, changelogs maintained by
  # scripts and named native paths keep their regular checks.
  PROSE = %w[
    README.md Readme.md LICENSE AGENTS.md CHANGELOG.md CODE_OF_CONDUCT.md
    CONTRIBUTING.md CRYSTAL_1_20_0_KB.md INCREMENTAL_PLAN.md NOTICE.md SECURITY.md
    UPGRADING.md WASM_CAPABILITIES.md WASM_GUIDE.md WASM_NEXT_STEPS.md
    docs_c4_implementation_notes.md .github/CONTRIBUTING.md .github/SUPPORT.md
    .github/pull_request_template.md benchmarks/type_worklist/README.md
    notes/upstream-1.22.3.md notes/upstream-sync.md
    doc/big_num.md doc/compress_mica.md doc/encoding_mica.md doc/http_tls_opt_in.md
    doc/regex_mica.md doc/rfc-map.md doc/yaml_mica.md
    IC_PHASE_0_DOCS.md IC_PHASE_1_WATCH.md IC_PHASE_2_CACHE.md IC_PHASE_3_PARALLEL_PARSE.md
    IC_PHASE_4_CODEGEN_CACHE.md IC_PHASE_5_PARALLEL_CHECKS.md IC_PHASE_6_SIGNATURES.md
    IC_PHASE_7_SEMANTIC.md
    .claude/skills/strict-crystal/SKILL.md
    .claude/skills/strict-crystal/references/measurement.md
    .claude/skills/strict-crystal/references/style.md
  ].freeze
  # These are copied site assets. They have no text lines. The whole-file
  # rule for an explicitly listed path takes priority over this exception.
  ART = %w[doc/brand/social-preview.png doc/brand/wordmark-dark.png doc/brand/wordmark-light.png].freeze

  def git(*args)
    text, status = Open3.capture2("git", *args)
    abort "git cannot read the requested change" unless status.success?
    text.b
  end

  # A zero count on one side is an insertion point, not a changed line.
  def ranges(patch)
    result = [[], []]
    patch.scan(/^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/) do |a, n, b, m|
      [[a,n], [b,m]].each_with_index do |(start,count),side|
        size = (count || "1").to_i
        result[side] << (start.to_i..start.to_i + size - 1) if size > 0
      end
    end
    result
  end

  def numbers(spans)
    return "-" if spans.empty?
    spans.map { |a| a.first == a.last ? a.first.to_s : "#{a.first}-#{a.last}" }.join(",")
  end

  def touches?(spans, first, last)
    spans.any? { |a| a.first <= last && first <= a.last }
  end

  # Resolve aliases before comparing jobs. This includes a step anchored
  # under Linux and reused on a Mac. Reject duplicate keys and documents.
  def check_keys(node)
    if node.mapping?
      names = node.children.each_slice(2).map do |key,_|
        raise Unclear unless key.scalar?
        key.value.downcase
      end
      raise Unclear unless names.uniq == names
    end
    node.children&.each { |child| check_keys(child) }
  end

  def mac_workflow(raw)
    tree = YAML.parse_stream(raw)
    raise Unclear unless tree.children.size == 1
    check_keys(tree)
    config = YAML.safe_load(raw, aliases: true)
    jobs = config.is_a?(Hash) && config["jobs"]
    raise Unclear unless jobs.is_a?(Hash) && jobs["macos"].is_a?(Hash)
    raise Unclear unless jobs.all? { |name, job| name.is_a?(String) && job.is_a?(Hash) }

    # These jobs gate scheduling. The Mac jobs use their success, not their
    # Linux compiler. If a producer supplies data, keep its definition too.
    order_only = %w[linux linux-build wasm32-simd llvm15-simd]
    visible = jobs.keys - order_only
    visible.concat(jobs.keys.select { |k| jobs[k]["runs-on"].to_s.match?(/macos|darwin/i) })
    seen = {}
    until visible.empty?
      name = visible.pop
      next if seen.key?(name)
      job = jobs[name]
      raise Unclear unless job
      seen[name] = job
      text = job.to_s
      Array(job["needs"]).each do |need|
        raise Unclear unless need.is_a?(String) && jobs.key?(need)
        consumed = text.match?(/needs\s*(?:\[|\.\s*#{Regexp.escape(need)}\s*\.\s*outputs\b|\}|\))/i)
        next if order_only.include?(need) && !consumed
        visible << need
      end
    end
    config.merge("jobs" => seen)
  end

  # Find the enclosing runtime if/unless chain, including an OS predicate
  # in an elsif. Only accept standalone, consistently indented blocks.
  # Unknown syntax, an unmatched end or an ambiguous string retains CI.
  def modifier?(line)
    line.match?(/\A *(?:(?:return|next|break|raise|pending!)(?:\s+.*?)?|[\w.@!?]+\([^()]*\))\s+(?:if|unless)\s+/) &&
      !line.rstrip.match?(/(?:&&|\|\||\\|,|\.)\z/)
  end

  def runtime_region(lines, index)
    line = lines.fetch(index)
    return [index,index] if modifier?(line)
    # A complete macro value is local to its expression. A runtime condition
    # using such a value still owns its entire if/else block.
    if line.match?(/\A *(?:[\w@.]+ *= *|[\w.]+\([^{}]*:\s*|[\w.]+\.)\{\{[^{}]*\}\}/)
      return [index,index]
    end
    prefix = line[/^ */]
    header = /\A#{prefix}(?:[\w@.]+ *= *)?(if|unless|elsif)\s/
    raise Unclear unless line.match?(header)
    start = index
    if line.match?(/\A#{prefix}elsif\s/)
      while start > 0
        start -= 1
        prev = lines.fetch(start)
        next if prev.strip.empty? || prev.start_with?(prefix + " ") || prev.start_with?(prefix + "elsif ")
        break
      end
    end
    raise Unclear unless lines[start].match?(/\A#{prefix}(?:[\w@.]+ *= *)?(?:if|unless)\s/)
    levels = [prefix.size]
    (start + 1...lines.size).each do |i|
      text = lines[i]
      next if text.strip.empty?
      depth = text[/^ */].size
      code = text.gsub(/"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'/, "s").strip
      # These boundaries have already been paired by the macro scan.
      next if depth > levels.last && code.match?(/\A\{%[^{}]*%\}\z/)
      raise Unclear if text.include?("\t") || code.match?(/["'\x60;]|<<[-~]|%\w?[\[({|]|\{%/)
      if code == "end"
        raise Unclear unless levels.pop == depth
        return [start,i] if levels.empty?
      elsif code.match?(/\A(?:elsif|else|when|in|rescue|ensure)\b/)
        raise Unclear unless depth == levels.last
      else
        raise Unclear if depth <= levels.last
        if code.match?(/(?:\A|=\s*)(?:if|unless|case|while|until|begin|select|for)\b|\bdo\b(?:\s*\|.*\|)?$/)
          levels << depth
        elsif !modifier?(text) && code.match?(/\bend\b|\b(?:if|unless|do|case|begin)\b/)
          raise Unclear
        end
      end
    end
    raise Unclear
  end

  def platform_line(raw, spans, flag)
    # Preserve line numbers while ignoring comments. The coarse match is
    # authoritative if we cannot recover the corresponding condition.
    lines = raw.lines.map do |line|
      line.gsub(/"(?:\\.|[^"\\])*"|(?:^|[ \t])#(?=\s|$).*$/) { |s| s.start_with?('"') ? s : "" }
    end
    code = lines.join
    position = ->(offset) { code[0...offset].count("\n") }
    matches = []
    code.scan(flag) do
      token = Regexp.last_match
      a = position.call(token.begin(0))
      b = position.call(token.end(0))
      return a+1 if touches?(spans,a+1,b+1)
      matches << [token.begin(0),a,b]
    end
    raise Unclear if matches.empty?
    # Macro delimiters nest independently of the Crystal in their bodies.
    stack = []
    regions = []
    cursor = 0
    code.scan(/\{%-?(.*?)-?%\}/m) do
      tag = Regexp.last_match
      body = tag[1].strip
      raise Unclear if body.include?("{%") || code[cursor...tag.begin(0)].include?("%}")
      cursor = tag.end(0)
      start = position.call(tag.begin(0))
      stop = position.call(cursor)
      relevant = body.match?(flag)
      matches.reject! { |offset,_,_| offset >= tag.begin(0) && offset < cursor }
      case body
      when /\A(?:if|unless|for)\s/, "begin"
        stack << [start,relevant]
      when /\Aelsif\s/, "else"
        raise Unclear if stack.empty?
        stack.last[1] ||= relevant
      when "end"
        raise Unclear if stack.empty?
        first, conditional = stack.pop
        regions << [first,stop] if conditional
      when /\Askip_file\s/
        regions << [start,stop] if relevant
      else
        raise Unclear
      end
    end
    raise Unclear unless stack.empty? && !code[cursor..-1].match?(/\{%|%\}/)
    matches.each do |_,a,b|
      raise Unclear if a != b
      regions << runtime_region(lines,a)
    end
    regions.each { |a,b| return a+1 if touches?(spans,a+1,b+1) }
    nil
  end

  def reason(file, kind, revisions, changed, flag)
    if file == WORKFLOW
      before, after = revisions.map { |oid| mac_workflow(git("show","#{oid}:#{file}")) }
      return [false,"Mac and shared workflow unchanged"] if before == after
      return [true,"Mac or shared workflow changed"]
    end
    return [true,kind] if kind && !kind.start_with?("flags ")
    if kind
      selected = kind.split.drop(1)
      revisions.each_with_index do |oid,side|
        next unless selected.include?(oid)
        line = platform_line(git("show","#{oid}:#{file}"), changed[side], flag)
        return [true,"OS branch at #{side.zero? ? 'old' : 'new'} line #{line}"] if line
      end
      return [false,"outside OS branches"]
    end
    return [false,"documentation"] if PROSE.include?(file)
    # The LLDB formatter is a standalone Python script. Neither the compiler
    # nor a Mac workflow step imports it.
    return [false,"standalone debugger formatter"] if file == "etc/lldb/crystal_formatters.py"
    if file.match?(%r{\A(?:(?:src|spec|samples|lib)/.*\.cr|(?:spec/wasm32|samples/wasm)/.*\.(?:mjs|html)|doc/.*\.(?:md|svg)|\.github/(?:ISSUE_TEMPLATE|PULL_REQUEST_TEMPLATE|workflows)/.+)\z})
      return [false,"no Mac-specific path or code"]
    end
    [true,"unrecognized path"]
  rescue Unclear, Psych::Exception, ArgumentError, SystemStackError
    [true,"uncertain structure"]
  end

  def select(base, head, flags, decisions)
    flag = /flag\?\s*\(?\s*[:"](?:#{flags})"?(?:[^a-zA-Z0-9_]|$)|\.(?:macos|apple|darwin)\?/
    # A single diff batches all required blobs, including in partial clones.
    raw = git("diff","--raw","-z","--no-renames","--no-ext-diff","--no-textconv",
              "--no-color","--patch","--unified=0",base,head)
    return ["skip",false,false] if raw.empty?
    index, patches = raw.split("\0\0",2)
    raise Unclear unless patches
    files = index.split("\0").each_slice(2).to_a
    pieces = patches.split(/^diff --git /).drop(1)
    raise Unclear unless pieces.size == files.size
    docs_only = true
    probe = false
    mac = false
    files.zip(pieces).each do |(meta, path),patch|
      changed = ranges(patch)
      # An opaque Git path or binary delta is never evidence of a safe skip.
      regular = meta.match?(/\A:(?:100[67]\d\d|000000) (?:100[67]\d\d|000000) /)
      run, why = if ART.include?(path) && regular && !decisions.key?(path)
                   [false,"known documentation image (binary)"]
                 elsif !path.match?(/\A[ -~]+\z/) || path.match?(/["\\]/) ||
                    !regular || changed.all?(&:empty?)
                   [true,"path or content has no reliable text ranges"]
                 elsif path == WORKFLOW && !meta.end_with?(" M")
                   [true,"workflow added or removed"]
                 else
                   reason(path, decisions[path], [base,head], changed, flag)
                 end
      docs_only &&= !run && PROSE.include?(path)
      probe ||= ["scripts/mac_change_scope.rb","scripts/build_fork_docs.sh"].include?(path)
      mac ||= run
      warn "  #{path.dump} old #{numbers(changed[0])} new #{numbers(changed[1])}: #{run ? 'run' : 'skip'} (#{why})"
    end
    [mac ? "run" : "skip",docs_only,docs_only || probe]
  rescue Unclear
    warn "  uncertain Git change structure: run"
    ["run",false,false]
  end
end

if $PROGRAM_NAME == __FILE__
  choices = {}
  STDIN.each_line do |line|
    next if line.chomp.empty?
    path, kind = line.chomp.split("\t",2)
    abort "missing change classification" unless kind
    choices[path.b] = kind
  end
  answer, docs, check = MacChangeScope.select(*ARGV, choices)
  if (output = ENV["DOCS_ONLY_OUTPUT"]) && !output.empty?
    File.open(output,"a") { |f| f.puts "docs_only=#{docs}", "check_docs=#{check}" }
  end
  puts answer
end
