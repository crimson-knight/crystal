# Compares what the compiler did with what each oracle expected, groups
# the disagreements, picks the smallest input of each group, and writes
# report.md, summary.json and the one-line result.txt. Also applies one
# mutant for part 3.
#
# Usage:
#   harness_report placement MANIFEST RESULTS_DIRECTORY OUTPUT_DIRECTORY COMPILER
#   harness_report specs MANIFEST PART_DIRECTORY OUTPUT_DIRECTORY COMPILER
#   harness_report docs MANIFEST PART_DIRECTORY
#   harness_report breaks MANIFEST PART_DIRECTORY KIND
#   harness_report mutate TREE MUTANTS_TSV MUTANT_ID
#   harness_report mutation PART_DIRECTORY MUTANTS_TSV
require "json"
require "html"

module Harness::Report
  PLACEMENT_ERROR = "@[Bounds] applies to methods"
  COMPUTED_ERROR  = "must have its name written out"
  UNKNOWN_ERROR   = "undefined constant NoSuchAnnotation"
  CONCRETE_ERROR  = "@[Bounds] needs a concrete type for"

  def self.read_tsv(path : String) : Array(Array(String))
    File.read_lines(path).reject { |line| line.empty? || line.starts_with?('#') }.map(&.split('\t'))
  end

  # What one command did, read from its exit status and first error line.
  enum Outcome
    Accepted
    PlacementRefused
    ComputedRefused
    UnknownRefused
    ConcreteRefused
    OtherRefusal
    SyntaxRefusal
    Crash
    Timeout
  end

  def self.outcome(exit_code : String, error : String) : Outcome
    return Outcome::Accepted if exit_code == "0"
    return Outcome::Timeout if exit_code.in?("124", "142")
    return Outcome::Crash if error.includes?("found a bug") || error.includes?("Arithmetic overflow")
    return Outcome::PlacementRefused if error.includes?(PLACEMENT_ERROR)
    return Outcome::ComputedRefused if error.includes?(COMPUTED_ERROR)
    return Outcome::UnknownRefused if error.includes?(UNKNOWN_ERROR)
    return Outcome::ConcreteRefused if error.includes?(CONCRETE_ERROR)
    return Outcome::SyntaxRefusal if error.matches?(/expecting|unexpected token|Syntax error|unterminated/i)
    Outcome::OtherRefusal
  end

  # The refusal each expected code asks for.
  REQUIRED_REFUSAL = {"R" => Outcome::PlacementRefused, "C" => Outcome::ComputedRefused, "U" => Outcome::UnknownRefused, "T" => Outcome::ConcreteRefused}

  def self.compiles?(compiler : String, path : String) : Bool
    Process.run(compiler, ["build", "--no-codegen", "--no-color", path], output: Process::Redirect::Close, error: Process::Redirect::Close).success?
  end

  # A disagreement, its group and its input.
  record Finding, group : String, id : Int32, bytes : Int32, detail : String

  def self.write_groups(output : String, list_of_findings : Array(Finding), source_directory : String, io : IO) : Int32
    groups = list_of_findings.group_by(&.group)
    Dir.mkdir_p(File.join(output, "smallest"))
    groups.keys.sort.each_with_index do |group, index|
      list = groups[group]
      smallest = list.min_by(&.bytes)
      target = File.join(output, "smallest", "group#{index + 1}_prog_#{smallest.id}.cr")
      File.copy(File.join(source_directory, "prog_#{smallest.id}.cr"), target)
      io.puts "### Group #{index + 1}: #{group}"
      io.puts
      io.puts "#{list.size} programs (ids #{list.map(&.id).first(12).join(", ")}#{list.size > 12 ? ", ..." : ""}). Smallest: prog_#{smallest.id}.cr (#{smallest.bytes} bytes), copied to `smallest/#{File.basename(target)}`."
      io.puts
      io.puts "Observed: #{smallest.detail}"
      io.puts
      io.puts "```crystal"
      io.puts File.read(File.join(source_directory, "prog_#{smallest.id}.cr")).gsub("\r\n", "\n")
      io.puts "```"
      io.puts
    end
    groups.size
  end

  # Whether the error in the output at *path* points at the annotation under
  # test, or at a call and names the macro whose text writes it. The valid
  # method in every program carries `@[Bounds(v: 1..2)]`; an error there is
  # at the wrong place.
  def self.points_at_annotation?(path : String) : Bool
    lines = File.read_lines(path)
    return true if lines.any?(&.matches?(/Error: .*Macro '.*' (writes|builds)/))
    caret = lines.rindex { |line| line.strip.matches?(/\A\^-*\z/) } || return false
    code = lines[caret - 1]? || return false
    code.includes?("@[") && !code.includes?("@[Bounds(v: 1..2)]")
  end

  # Part 2a.
  def self.placement(manifest_path : String, results : String, output : String, compiler : String) : Nil
    rows = read_tsv(manifest_path)
    header = rows.shift
    column = header.each_with_index.to_h
    programs = File.dirname(manifest_path)
    counts = Hash(String, Int32).new(0)
    list_of_findings = [] of Finding
    list_of_documented = [] of Finding
    rows.each do |row|
      id = row[column["id"]].to_i
      row_path = File.join(results, "row_#{id}.tsv")
      unless File.exists?(row_path)
        counts["missing"] += 1
        next
      end
      result = File.read(row_path).chomp.split('\t', 8)
      build_exit, tool_exit, left = result[1], result[2], result[3]
      build_error = result[4]? || ""
      tool_error = result[5]? || ""
      docs_exit = result[6]? || "missing"
      docs_error = result[7]? || ""
      build = outcome(build_exit, build_error)
      tool = outcome(tool_exit, tool_error)
      docs = outcome(docs_exit, docs_error)
      expected_build = row[column["expect_build"]]
      expected_tool = row[column["expect_tool"]]
      expected_docs = row[column["expect_docs"]]
      documented = row[column["documented"]]
      place = row[column["place"]]
      kind = row[column["kind"]]
      spelling = row[column["spelling"]]
      bytes = row[column["bytes"]].to_i

      # A program the generator got wrong, or a spelling the parser does
      # not take, says nothing about placement.
      if (build.syntax_refusal? || build.other_refusal?) && !compiles?(compiler, File.join(programs, "ctrl_#{id}.cr"))
        counts["invalid program (its control does not compile)"] += 1
        next
      end
      counts["valid"] += 1
      counts["shape #{place}"] += 1 if place.in?("shared-name", "body-end", "inherited-parameter")

      problems = [] of String
      # Its control compiles, so a syntax error comes from the annotation's
      # spelling, which the parser must take.
      problems << "build refuses the spelling: #{build_error}" if build.syntax_refusal?
      {
        {"build", build, expected_build, build_error},
        {"tool", tool, expected_tool, tool_error},
        {"docs", docs, expected_docs, docs_error},
      }.each do |command, observed, expected, error|
        next if command == "tool" && tool_exit == "absent"
        if observed.crash? || observed.timeout?
          problems << "#{command} #{observed.to_s.downcase}: #{error}"
        elsif expected == "A"
          if observed.placement_refused? || observed.computed_refused? || observed.unknown_refused? || observed.concrete_refused?
            problems << "#{command} falsely refuses"
          elsif !observed.accepted?
            problems << "#{command} refuses with another error: #{error}"
          end
        elsif observed.accepted?
          problems << "#{command} silently accepts"
        elsif observed != REQUIRED_REFUSAL[expected]
          problems << "#{command} refuses with another error: #{error}"
        elsif !points_at_annotation?(File.join(results, "#{command}_#{id}.txt"))
          problems << "#{command} refuses at another line"
        end
      end
      if tool_exit == "absent"
        counts["programs without a tool to ask"] += 1
      elsif tool_exit != "0" && left != "0"
        problems << "tool refuses but leaves #{left} files"
      elsif tool_exit == "0" && left != "1"
        problems << "tool succeeds and leaves #{left} files"
      end
      # The tool types the program the build types: the two never differ.
      counts["build and tool differ"] += 1 if build != tool && tool_exit != "absent"
      # A documented limit is expected behavior; its programs are counted
      # so the limit's size is on the record.
      if documented != "none"
        counts["documented limit #{documented}"] += 1
        list_of_documented << Finding.new("#{documented} | place #{place} | #{kind}", id, bytes, "")
      end
      if problems.empty?
        counts["agree"] += 1
        next
      end
      direction = problems.map { |problem| problem.split(':').first }.join(" + ")
      detail = problems.join("; ")
      counts["disagree"] += 1
      counts["silently accepted"] += 1 if detail.includes?("silently accepts")
      counts["falsely refused"] += 1 if detail.includes?("falsely refuses")
      counts["crash or timeout"] += 1 if detail.includes?("crash") || detail.includes?("timeout")
      counts["other error"] += 1 if detail.includes?("another error")
      list_of_findings << Finding.new("#{direction} | place #{place} | #{kind}#{kind == "Real" ? " | spelling #{spelling}" : ""}", id, bytes, detail)
    end

    File.open(File.join(output, "report.md"), "w") do |io|
      io.puts "## Part 2a placement"
      io.puts
      counts.keys.sort.each { |key| io.puts "- #{key}: #{counts[key]}" }
      io.puts
      groups = write_groups(output, list_of_findings, programs, io)
      counts["distinct"] = groups
      io.puts "## Documented limits seen (expected behavior, counted apart)"
      io.puts
      list_of_documented.group_by(&.group).each do |group, list|
        io.puts "- #{group}: #{list.size} programs, smallest prog_#{list.min_by(&.bytes).id}.cr"
      end
    end
    File.write(File.join(output, "summary.json"), counts.to_json)
    line = "programs=#{rows.size} valid=#{counts["valid"]} agree=#{counts["agree"]} disagree=#{counts["disagree"]} " \
           "(silently-accepted=#{counts["silently accepted"]}, falsely-refused=#{counts["falsely refused"]}, " \
           "crash=#{counts["crash or timeout"]}, other-error=#{counts["other error"]}) distinct=#{counts["distinct"]} " \
           "build-tool-differ=#{counts["build and tool differ"]} no-tool=#{counts["programs without a tool to ask"]} " \
           "shapes=#{counts.select { |key, _| key.starts_with?("shape ") }.values.sum} " \
           "documented=#{counts.select { |key, _| key.starts_with?("documented") }.values.sum} " \
           "excluded=#{counts["invalid program (its control does not compile)"] + counts["missing"]}"
    File.write(File.join(output, "result.txt"), line)
    puts line
  end

  # One example in a JUnit report.
  record Example, program : Int32, name : String, status : String

  def self.read_junit(path : String) : Array(Example)
    return [] of Example unless File.exists?(path)
    list = [] of Example
    File.read(path).scan(/<testcase file="([^"]*)" classname="[^"]*" name="([^"]*)" line="\d+"(?: time="[^"]*")?(\/?)>\s*(?:<(failure|error|skipped))?/) do |match|
      program = match[1][/spec_(\d+)\.cr/, 1]?.try(&.to_i) || -1
      status = match[3] == "/" ? "success" : (match[4]? || "failure")
      list << Example.new(program, HTML.unescape(match[2]), status)
    end
    list
  end

  # Messages the Bounds code writes when it refuses a method; a refusal
  # without one is a raw compiler error.
  BOUNDS_MESSAGES = /@\[Bounds\]|for '|limit|fixture|construct|constructor|ambiguous|expected a|expected an|private to|generated length|exception class|receiver|is protected|is private|concrete|named limits|parameter|returns|cannot write a spec/

  def self.normalized(text : String) : String
    text.gsub(/\d+/, "N").gsub(/\s+/, " ").strip[0, 160]
  end

  def self.crashed?(exit_code : String, error : String) : Bool
    error.includes?("found a bug") || error.includes?("Arithmetic overflow") || exit_code.in?("124", "142")
  end

  # The text after PREFIX in the first of *list_of_expectations* that
  # starts with it.
  def self.expected(list_of_expectations : Array(String), prefix : String) : String?
    list_of_expectations.find(&.starts_with?(prefix)).try(&.lchop(prefix))
  end

  # Every owner and bound kind the tool supports, by its shape name.
  SUPPORTED_KINDS = %w(top-level class-method abstract-class-method module-method instance-default
    instance-defaulted-initialize instance-untyped-splat instance-untyped-double-splat struct-instance
    generic-class-method).map { |kind| "owner:#{kind}" } +
                    %w(Int8 Int16 Int32 Int64 UInt8 UInt16 UInt32 UInt64).map { |type| "int:#{type}" } +
                    %w(Float32 Float64).map { |type| "float:#{type}" } +
                    %w(String Int32 UInt8 Bool Float64 Int8).map { |type| "list:#{type}" } +
                    %w(string-size bytes-size array-size nilable-marker non-nil-marker second-bounded-parameter returns)

  # How many must-write programs each of those needs, and all together.
  MINIMUM_PER_KIND   =  10
  MINIMUM_MUST_WRITE = 400

  def self.list_of_kinds(shapes : String) : Array(String)
    SUPPORTED_KINDS.select { |kind| ",#{shapes},".matches?(/,#{Regex.escape(kind)}[:,]/) }
  end

  # The JSON object *field* holds in *text*, which has no spaces.
  def self.field_text(text : String, field : String) : String
    start = text.index(%("#{field}":{)) || return ""
    depth = 0
    text.each_char_with_index do |char, index|
      next if index < start
      depth += 1 if char == '{'
      depth -= 1 if char == '}'
      return text[start..index] if char == '}' && depth == 0
    end
    ""
  end

  # Part 2d: what `crystal docs --format=json` says about each program,
  # held to its rules as drawn.
  def self.docs(manifest_path : String, part : String) : Nil
    rows = read_tsv(manifest_path)
    column = rows.shift.each_with_index.to_h
    counts = Hash(String, Int32).new(0)
    list_of_problems = [] of String
    rows.each do |row|
      id = row[column["id"]]
      shapes, expect = row[column["shapes"]], row[column["expect"]]
      next if shapes.starts_with?("case:")
      exit_code, error = File.read(File.join(part, "rows", "row_#{id}.tsv")).chomp.split('\t', 2)
      if expect.starts_with?("refuse-both:")
        counts["must refuse"] += 1
        reason = expect.lchop("refuse-both:")
        exit_code != "0" && error.includes?(reason) ? (counts["refused for that reason"] += 1) : (list_of_problems << "#{id}: docs do not refuse for: #{reason}")
        next
      end
      if exit_code != "0"
        list_of_problems << "#{id}: docs refuse: #{error}"
        next
      end
      if shapes.includes?("owner:private-class-method")
        counts["private owner, not documented"] += 1
        next
      end
      text = JSON.parse(File.read(File.join(part, "json", "#{id}.json")))
      bounds = bounds_of(text, "pick_#{id}")
      if bounds.nil?
        list_of_problems << "#{id}: no Bounds section"
        next
      end
      JSON.parse(row[column["limits"]]).as_h.each do |field, wanted|
        counts["texts compared"] += 1
        said, prefix = bounds[field]?.try(&.as_s) || "nothing", wanted["docs"].as_s
        if said == prefix || said.starts_with?("#{prefix}; raises ::")
          counts["texts as declared"] += 1
        else
          list_of_problems << "#{id}: #{field} is #{prefix}, and docs say #{said}"
        end
      end
    end
    File.write(File.join(part, "problems.txt"), list_of_problems.join('\n'))
    line = "texts=#{counts["texts compared"]} as-declared=#{counts["texts as declared"]}; must-refuse=#{counts["must refuse"]} " \
           "refused-for-reason=#{counts["refused for that reason"]}; private-owner=#{counts["private owner, not documented"]}; problems=#{list_of_problems.size}"
    File.write(File.join(part, "result.txt"), line)
    puts line
    list_of_problems.first(10).each { |problem| puts "  #{problem}" }
  end

  # The "bounds" object of the method *name*, anywhere in the docs' JSON.
  def self.bounds_of(node : JSON::Any, name : String) : Hash(String, JSON::Any)?
    if object = node.as_h?
      if object["name"]?.try(&.as_s?) == name && (bounds = object["bounds"]?)
        return bounds.as_h
      end
      object.each_value { |value| bounds_of(value, name).try { |found| return found } }
    elsif list = node.as_a?
      list.each { |value| bounds_of(value, name).try { |found| return found } }
    end
    nil
  end

  # Part 2b.
  def self.specs(manifest_path : String, part : String, output : String, compiler : String) : Nil
    rows = read_tsv(manifest_path)
    header = rows.shift
    column = header.each_with_index.to_h
    programs = File.dirname(manifest_path)
    guarded = Hash(Int32, Array(Example)).new { |hash, key| hash[key] = [] of Example }
    unguarded = Hash(Int32, Array(Example)).new { |hash, key| hash[key] = [] of Example }
    weak = Hash(Int32, Array(Example)).new { |hash, key| hash[key] = [] of Example }
    build_failures = {} of Int32 => String
    Dir.glob(File.join(part, "batches", "*")).each do |directory|
      next unless File.directory?(directory)
      name = File.basename(directory)
      mode = name.starts_with?("guarded") ? guarded : (name.starts_with?("weak") ? weak : unguarded)
      Dir.glob(File.join(directory, "*.xml")).each do |xml|
        read_junit(xml).each { |example| mode[example.program] << example }
      end
      if mode == guarded
        Dir.glob(File.join(directory, "single-*.status")).each do |status|
          next unless File.read(status).starts_with?("build-failed")
          id = File.basename(status)[/single-(\d+)/, 1].to_i
          log = status.sub(".status", ".build.txt")
          build_failures[id] = File.exists?(log) ? (File.read_lines(log).find(&.includes?("Error")) || "build failed") : "build failed"
        end
      end
    end

    counts = Hash(String, Int32).new(0)
    list_of_findings = [] of Finding
    list_of_extra = [] of Finding
    # Per case-book shape: programs that agree and programs in all.
    case_book = Hash(String, {Int32, Int32}).new({0, 0})
    # Per supported owner and bound kind: the must-write programs holding it.
    coverage = SUPPORTED_KINDS.to_h { |kind| {kind, 0} }
    rows.each do |row|
      id = row[column["id"]].to_i
      bytes = row[column["bytes"]].to_i
      catchable = row[column["catchable"]] == "1"
      # The fields whose guard is too weak in the weak run.
      list_of_weak_fields = row[column["weak"]] == "0" ? [] of String : row[column["weak"]].split(',')
      expect = row[column["expect"]]
      shapes = row[column["shapes"]]
      label = shapes.starts_with?("case:") ? shapes.lchop("case:") : nil
      list_of_expectations = expect == "any" ? [] of String : expect.split(";;")
      row_path = File.join(part, "rows", "row_#{id}.tsv")
      unless File.exists?(row_path)
        counts["missing"] += 1
        next
      end
      result = File.read(row_path).chomp.split('\t', 11)
      control_exit, build_exit, tool_exit, written, left = result[1], result[2], result[3], result[4], result[5]
      build_error = result[6]? || ""
      tool_error = result[7]? || ""
      api_exit = result[8]? || ""
      api_written = result[9]? || ""
      api_error = result[10]? || ""
      if control_exit != "0"
        counts["invalid program (its control does not compile)"] += 1
        counts["invalid case-book shape"] += 1 if label
        next
      end
      counts["valid"] += 1
      # The outcomes predicted for the random programs, and what happened.
      if label.nil?
        if list_of_expectations.empty?
          counts["unjudged"] += 1
        elsif list_of_expectations.includes?("write")
          counts["must write"] += 1
          counts["must write, written"] += 1 if tool_exit == "0" && written == "1"
          list_of_kinds(shapes).each { |kind| coverage[kind] += 1 }
        else
          counts["must refuse"] += 1
          reason = expect.lchop("refuse-tool:").lchop("refuse-both:")
          counts["must refuse, refused for that reason"] += 1 if tool_exit != "0" && reason.split("||").any? { |text| tool_error.includes?(text) }
        end
      end
      problems = [] of String
      refuse_both = expected(list_of_expectations, "refuse-both:")
      refuse_tool = expected(list_of_expectations, "refuse-tool:")
      wanted_refusal = refuse_both || refuse_tool
      must_write = list_of_expectations.includes?("write")

      # The build.
      if crashed?(build_exit, build_error)
        problems << "build crashes: #{build_error}"
      elsif refuse_both
        if build_exit == "0"
          problems << "build accepts a shape it must refuse"
        elsif !build_error.includes?(refuse_both)
          problems << "build refuses with another error: #{build_error}"
        end
      elsif build_exit != "0"
        problems << "build refuses a program whose control compiles: #{build_error}"
      end

      # The tool.
      if tool_exit != "0"
        if crashed?(tool_exit, tool_error)
          problems << "tool crashes: #{tool_error}"
        elsif written == "1" || left != "0"
          problems << "tool refuses but leaves files"
        elsif must_write
          problems << "tool refuses a shape it must write: #{tool_error}"
        elsif wanted_refusal && wanted_refusal.split("||").none? { |text| tool_error.includes?(text) }
          problems << "tool refuses with another error: #{tool_error}"
        else
          counts["refused cleanly"] += 1
          if tool_error.includes?("cannot write a spec that passes")
            list_of_extra << Finding.new("refusal comes from the check of the written calls: #{normalized(tool_error.sub(/^.*Error: /, ""))}", id, bytes, tool_error)
          elsif !tool_error.matches?(BOUNDS_MESSAGES)
            list_of_extra << Finding.new("refusal is a raw compiler error: #{normalized(tool_error.sub(/^.*Error: /, ""))}", id, bytes, tool_error)
          end
        end
      elsif written != "1"
        problems << "tool exits 0 without writing the spec"
      elsif wanted_refusal
        problems << "tool writes a spec for a shape it must refuse"
      else
        counts["spec written"] += 1
        examples = guarded[id]
        spec_text = File.read(File.join(part, "gen", id.to_s, "spec_#{id}.cr"))
        has_probe = spec_text.includes?(%(it "refuses the wrong type for ))
        problems << "spec has no wrong-type probe" if list_of_expectations.includes?("probe") && !has_probe
        problems << "spec has a wrong-type probe nothing can fail" if list_of_expectations.includes?("no-probe") && has_probe
        if failure = build_failures[id]?
          problems << "spec does not compile: #{failure}"
        elsif examples.empty?
          problems << "spec did not run (no JUnit result)"
        else
          failing = examples.reject { |example| example.status == "success" }
          if list_of_expectations.includes?("bad-default")
            unless failing.size == 1 && failing.first.name.includes?("uses the default for ")
              problems << "spec does not fail on the bad default alone: #{failing.map(&.name).first(3).join(" / ")}"
            end
          elsif !failing.empty?
            problems << "spec fails against the correct method: #{failing.map(&.name).first(3).join(" / ")}"
          end
          refusals = unguarded[id].select { |example| example.name.matches?(/(^| )refuses [^ ]+ = /) }
          # Only a failed expectation is a catch: a skipped example or an
          # unrelated error is not.
          passing = refusals.reject { |example| example.status == "failure" }
          if !passing.empty?
            problems << "refusal example passes against the unguarded method: #{passing.map(&.name).first(3).join(" / ")}"
          elsif catchable && refusals.empty?
            problems << "no example catches the removed guard"
          end
          list_of_weak_fields.each do |field|
            counts["weak guards"] += 1
            weak_refusals = weak[id].select { |example| example.name.matches?(/(^| )refuses #{field} = /) }
            if weak_refusals.empty?
              problems << "the weak-guard run gave no refusal example for #{field}"
            elsif weak_refusals.none? { |example| example.status == "failure" }
              problems << "no example catches the weak guard of #{field}: #{weak_refusals.map(&.name).first(4).join(" / ")}"
            else
              counts["weak guard caught"] += 1
            end
          end
          counts["spec passes and catches the guard"] += 1 if problems.empty?
        end
      end

      # The OpenAPI output.
      if crashed?(api_exit, api_error)
        problems << "--openapi crashes: #{api_error}"
      elsif api_exit != "0" && api_written == "1"
        problems << "--openapi refuses but leaves its file"
      elsif api_exit == "0" && api_written != "1"
        problems << "--openapi exits 0 without writing"
      elsif refuse_both && api_exit == "0"
        problems << "--openapi accepts a shape the build refuses"
      elsif list_of_expectations.includes?("openapi-write")
        if api_exit != "0"
          problems << "--openapi refuses a shape it must write: #{api_error}"
        else
          text = File.read(File.join(part, "openapi", id.to_s, "openapi_#{id}.json"))
          list_of_expectations.each do |expectation|
            if (wanted = expectation.lchop?("openapi-has:")) && !text.includes?(wanted)
              problems << "--openapi output lacks #{wanted}"
            elsif (unwanted = expectation.lchop?("openapi-lacks:")) && text.includes?(unwanted)
              problems << "--openapi output holds #{unwanted}"
            end
          end
        end
      end

      if label.nil? && api_exit == "0" && api_written == "1"
        text = File.read(File.join(part, "openapi", id.to_s, "openapi_#{id}.json")).gsub(/\s+/, "")
        JSON.parse(row[column["limits"]]).as_h.each do |field, wanted|
          counts["OpenAPI limits compared"] += 1
          limits = wanted["openapi"].as_s
          problems << "--openapi output has no #{limits} for #{field}" unless field_text(text, field).includes?(limits)
        end
      end

      if label
        agreeing, total = case_book[label]
        case_book[label] = {agreeing + (problems.empty? ? 1 : 0), total + 1}
      end
      if problems.empty?
        counts["agree"] += 1
        next
      end
      counts["disagree"] += 1
      kind = problems.first.split(':').first
      counts[kind] += 1
      detail = problems.first.split(':', 2)[1]?.try(&.strip) || ""
      group = label ? "case #{label}: #{kind}" : "#{kind}: #{normalized(detail.sub(/^.*Error: /, ""))}"
      list_of_findings << Finding.new(group, id, bytes, "#{problems.join("; ")} [shapes #{shapes}] [expect #{expect}]")
    end

    held = case_book.count { |_, (agreeing, total)| agreeing == total }
    # Too few supported programs of a kind would say little about it.
    list_of_thin = coverage.select { |_, count| count < MINIMUM_PER_KIND }.map { |kind, count| "#{kind}=#{count}" }
    list_of_thin << "must-write=#{counts["must write"]}" if counts["must write"] < MINIMUM_MUST_WRITE
    File.open(File.join(output, "report.md"), "w") do |io|
      io.puts "## Part 2b generated specs"
      io.puts
      counts.keys.sort.each { |key| io.puts "- #{key}: #{counts[key]}" }
      io.puts
      counts["distinct"] = write_groups(output, list_of_findings, programs, io)
      io.puts "## Case-book shapes (programs that agree / programs)"
      io.puts
      case_book.keys.sort.each do |key|
        agreeing, total = case_book[key]
        io.puts "- #{key}: #{agreeing}/#{total}#{agreeing == total ? "" : " DISAGREES"}"
      end
      io.puts
      io.puts "## Must-write programs per supported owner and bound kind"
      io.puts
      coverage.each { |kind, count| io.puts "- #{kind}: #{count}#{count < MINIMUM_PER_KIND ? " THIN" : ""}" }
      io.puts
      io.puts "## Extra checks (reported apart)"
      io.puts
      Dir.mkdir_p(File.join(output, "extra"))
      counts["extra distinct"] = list_of_extra.group_by(&.group).size
      counts["extra"] = list_of_extra.size
      list_of_extra.group_by(&.group).each do |group, list|
        smallest = list.min_by(&.bytes)
        File.copy(File.join(programs, "prog_#{smallest.id}.cr"), File.join(output, "extra", "prog_#{smallest.id}.cr"))
        io.puts "- #{group}: #{list.size} programs, smallest prog_#{smallest.id}.cr (#{smallest.bytes} bytes)"
      end
    end
    File.write(File.join(output, "summary.json"), counts.to_json)
    line = "must-write=#{counts["must write"]} written=#{counts["must write, written"]}; " \
           "must-refuse=#{counts["must refuse"]} refused-for-reason=#{counts["must refuse, refused for that reason"]}; " \
           "unjudged=#{counts["unjudged"]}; openapi-limits=#{counts["OpenAPI limits compared"]}; thin-kinds=#{list_of_thin.empty? ? "none" : list_of_thin.join(",")}; " \
           "programs=#{rows.size} valid=#{counts["valid"]} agree=#{counts["agree"]} (refused-cleanly=#{counts["refused cleanly"]}, " \
           "spec-passes-and-catches=#{counts["spec passes and catches the guard"]}) disagree=#{counts["disagree"]} distinct=#{counts["distinct"]} " \
           "case-book-shapes-held=#{held}/#{case_book.size} weak-guards-caught=#{counts["weak guard caught"]}/#{counts["weak guards"]} " \
           "extra-checks=#{counts["extra"]} (distinct #{counts["extra distinct"]}) excluded=#{counts["invalid program (its control does not compile)"] + counts["missing"]} " \
           "(case-book shapes among them: #{counts["invalid case-book shape"]})"
    File.write(File.join(output, "result.txt"), line)
    puts line
  end

  record Mutant, id : String, file : String, occurrence : Int32, old : String, replacement : String, description : String

  # What the rules in `specs` make of a compiler that refuses one supported
  # kind on purpose (part 2c): every must-write program of that kind must
  # show as a needless refusal, and no other one may.
  def self.breaks(manifest_path : String, part : String, kind : String) : Nil
    rows = read_tsv(manifest_path)
    column = rows.shift.each_with_index.to_h
    must_write = written = of_kind = caught = elsewhere = 0
    rows.each do |row|
      shapes = row[column["shapes"]]
      next if shapes.starts_with?("case:") || !row[column["expect"]].starts_with?("write")
      result = File.read(File.join(part, "rows", "row_#{row[column["id"]]}.tsv")).chomp.split('\t', 11)
      next if result[1] != "0"
      must_write += 1
      refused = result[3] != "0" || result[4] != "1"
      written += 1 unless refused
      if list_of_kinds(shapes).includes?(kind)
        of_kind += 1
        caught += 1 if refused && result[7].includes?("harness break")
      elsif refused
        elsewhere += 1
      end
    end
    verdict = of_kind >= MINIMUM_PER_KIND && caught == of_kind && elsewhere == 0 ? "caught" : "NOT CAUGHT"
    line = "#{kind}: #{verdict} (must-write=#{must_write} written=#{written}; of this kind=#{of_kind} needlessly refused=#{caught}; other kinds refused=#{elsewhere})"
    File.write(File.join(part, "result.txt"), line)
    puts line
  end

  def self.read_mutants(path : String) : Array(Mutant)
    read_tsv(path).map do |row|
      unescape = ->(text : String) { text.gsub(/\\(\\|n)/) { |match| match == "\\n" ? "\n" : "\\" } }
      Mutant.new(row[0], row[1], row[2].to_i, unescape.call(row[3]), unescape.call(row[4]), row[5])
    end
  end

  # Applies one mutant in place. Prints "applied" or "not-applicable".
  def self.mutate(tree : String, mutants_path : String, id : String) : Nil
    mutant = read_mutants(mutants_path).find { |candidate| candidate.id == id } || abort("no mutant #{id}")
    path = File.join(tree, mutant.file)
    text = File.read(path)
    position = -1
    mutant.occurrence.times do
      position = text.index(mutant.old, position + 1) || -1
      break if position < 0
    end
    if position < 0
      puts "not-applicable"
      return
    end
    File.write(path, text[0, position] + mutant.replacement + text[(position + mutant.old.size)..])
    puts "applied"
  end

  # Part 3 summary from rows/ID.tsv: id, status, detail.
  def self.mutation(part : String, mutants_path : String) : Nil
    mutants = read_mutants(mutants_path)
    counts = Hash(String, Int32).new(0)
    File.open(File.join(part, "report.md"), "w") do |io|
      io.puts "## Part 3 mutation"
      io.puts
      io.puts "| Mutant | File | Change | Result | Detail |"
      io.puts "|---|---|---|---|---|"
      mutants.each do |mutant|
        row_path = File.join(part, "rows", "#{mutant.id}.tsv")
        status, detail = File.exists?(row_path) ? File.read(row_path).chomp.split('\t', 2) + [""] : ["not-run", ""]
        counts[status] += 1
        io.puts "| #{mutant.id} | #{File.basename(mutant.file)} | #{mutant.description} | #{status} | #{detail.to_s.gsub('|', '/')[0, 200]} |"
      end
    end
    applicable = counts.reject { |key, _| key.in?("not-applicable", "not-run") }.values.sum
    killed = counts["killed-by-compiler-specs"] + counts["killed-by-cli-spec"] + counts["stillborn"]
    line = "mutants=#{applicable} killed=#{killed} (compiler-specs=#{counts["killed-by-compiler-specs"]}, cli-spec=#{counts["killed-by-cli-spec"]}, " \
           "does-not-compile=#{counts["stillborn"]}) survived=#{counts["survived"]} inconclusive=#{counts["inconclusive"]} not-applicable=#{counts["not-applicable"]} not-run=#{counts["not-run"]}"
    File.write(File.join(part, "result.txt"), line)
    puts line
  end
end

usage = "usage: harness_report placement|specs|mutate|mutation ..."
case ARGV[0]?
when "placement" then Harness::Report.placement(ARGV[1], ARGV[2], ARGV[3], ARGV[4])
when "specs"     then Harness::Report.specs(ARGV[1], ARGV[2], ARGV[3], ARGV[4])
when "docs"      then Harness::Report.docs(ARGV[1], ARGV[2])
when "breaks"    then Harness::Report.breaks(ARGV[1], ARGV[2], ARGV[3])
when "mutate"    then Harness::Report.mutate(ARGV[1], ARGV[2], ARGV[3])
when "mutation"  then Harness::Report.mutation(ARGV[1], ARGV[2])
else                  abort usage
end
