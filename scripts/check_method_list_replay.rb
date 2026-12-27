# frozen_string_literal: true

# Generate SMT-LIB for the decision the compiler and the state walk use.
# Each question asks for a violation. An unsatisfiable answer proves the
# named property under its incoming facts. A change outside this small
# translation needs a new derivation. The compiler specs check the input
# facts, including the lexical owner, physical location and macro effects.
def source(path)
  File.read(File.expand_path("../src/compiler/crystal/#{path}.cr", __dir__)).lines
      .map(&:strip).reject { |line| line.empty? || line.start_with?("#") }.join("\n")
end

def extract(text, pattern, rule)
  matches = text.scan(pattern)
  abort "#{rule}: expected one production rule, found #{matches.size}" unless matches.size == 1
  matches.first
end

def predicate(source, operand, rule)
  op, value = extract(source, /#{operand} (<=|>=|==|!=|<|>) (\d+)(?:_u8)?$/, rule)
  op = {"==" => "=", "!=" => "distinct"}.fetch(op, op)
  ->(variable) { "(#{op} #{variable} #{value})" }
end

def required(text, fragment, rule)
  abort "#{rule}: missing production step #{fragment}" unless text.include?(fragment)
end

def obligation(title, facts, conclusion)
  puts %((echo "#{title}")\n(push)\n(assert #{facts})\n(assert (not #{conclusion}))\n(check-sat)\n(pop))
end

methods = source("infer_reuse/method_listing")
edit = source("infer_reuse/file_edit")
writer = source("types")
retyper = source("infer_reuse/retyper")
slot = source("semantic/restrictions").split("def insertion_point(", 2).fetch(1).split("def compare_strictness(", 2).first
required(writer, "index, replaces = metadata.insertion_point(list_of_overloads, self)", "live insertion")
required(methods, "insertion, replaces = candidate.insertion_point(group, owner)", "replay insertion")
required(slot, "list_of_overloads.each_with_index do |existing, index|\ncomparison = compare_strictness(existing, owner)", "first win")
required(slot, "return {index.to_u32, comparison.zero?}", "override")
required(slot, "{list_of_overloads.size.to_u32, false}", "append")
hit = predicate(slot, "if comparison && comparison", "insertion")
surplus = predicate(methods, /if list_of_defs\.count \{ [^\n]+ \}/, "removal")
new_group = predicate(methods, /refuse_order\(owner\) unless group\.size/, "addition")
advance, width = extract(methods, /^position \+= (\d+)_u(\d+)$/, "flattening cursor")
consume, read_width = extract(methods, /^@next_read_index \+= (\d+)_u(\d+)$/, "read cursor")
required(methods, "refuse_order(owner) unless list_of_defs[position]?.try(&.same?(entry.def))", "definition identity")
required(methods, "list_of_defs.insert(position, entry.def)", "add at boundary")
required(methods, "refuse_order(owner) unless position == list_of_defs.size", "complete list")
required(methods, "refuse_order(owner) if replaces", "override needs fresh typing")
required(methods, "list_of_declarations.sort_by!(&.first)", "physical order")
required(methods, "refuse_order(owner) unless list_of_sites.add?(site)", "unique sites")
required(methods, "position = location <=> opening\nrefuse_order(type) unless position && position.positive? && location.column_number.positive?", "after opening")
required(retyper, "replay.check_origins(@list_of_file_edits)", "source witness")
required(methods, "refuse_order(owner) unless list_of_edits.any? { |edit| edit.direct_declarations.includes?(direct) }", "direct declaration")

# Set membership is equality of the record fields. Translate the actual
# constructors on both sides, so omission or repetition of a field matters.
def fields(text, pattern, names)
  args = extract(text, pattern, "lexical witness").first.split(", ")
  args.map { |arg| names.fetch(arg) }
end

left = fields(edit, /direct_declarations\.add\(FileEdit::DirectDeclaration\.new\((.*)\)\)$/,
              "opening" => "owner", "site" => "event", "span.a_def.name" => "name", "!receiver.nil?" => "side")
right = fields(methods, /direct = FileEdit::DirectDeclaration\.new\((.*)\)$/,
               "openings.first" => "expected", "site" => "site", "a_def.name" => "key", "owner.metaclass?" => "meta")
abort "lexical witness: incompatible keys" unless left.size == right.size
direct = "(and #{left.zip(right).map { |x, y| "(= #{x} #{y})" }.join(" ")})"

puts "(set-logic QF_UFLIA)"
%w[n i j old added read kept size position input answer owner expected event site name key side meta].each do |id|
  puts "(declare-const #{id} Int)"
end
puts "(declare-const comparable Bool)"
puts "(declare-fun order (Int) Int)"
puts "(declare-fun accepts (Int) Bool)"
puts "(define-fun length ((x Int)) Bool (and (<= 0 x) (<= x 2147483647)))"
puts "(define-fun win ((k Int)) Bool (and (accepts k) #{hit.call('(order k)')}))"
puts "(define-fun eligible ((k Int) (other Int)) Bool
        (and (<= 0 k) (<= k n) (or (= k n) (win k))
             (=> (and (<= 0 other) (< other k)) (not (win other)))))"

obligation("An empty group starts at zero", "(and (= n 0) (eligible i 0))", "(= i 0)")
obligation("A stricter or equivalent declaration wins",
           "(and comparable (<= input 0))", "(and comparable #{hit.call('input')})")
obligation("A weaker or incomparable declaration passes",
           "(or (not comparable) (> input 0))", "(not (and comparable #{hit.call('input')}))")
# Instantiate the prefix condition of each scan at the other scan's stop.
obligation("Two scans have one earliest stop", "(and (length n) (eligible i j) (eligible j i))", "(= i j)")
obligation("A deletion leaves no pair to invert", "(and (length n) (not #{surplus.call('n')}))", "(<= n 1)")
obligation("A new name has a single definition", "(and (length n) #{new_group.call('n')})", "(= n 1)")
obligation("The site identifies a physical event", direct, "(= site event)")
obligation("A retained declaration has its own lexical owner", direct, "(= owner expected)")
obligation("An instance and a class declaration stay distinct", direct, "(and (= side meta) (= name key))")
obligation("A nested copy cannot be the owner's declaration", "(and (= owner 7) (= expected 6) (= site 8) (= event 8))", "(not #{direct})")
# A pair of arbitrary direct witnesses. Uniqueness is checked before sorting.
puts "(declare-const other-site Int)\n(declare-const other-event Int)"
other = direct.gsub(/\bsite\b/, "other-site").gsub(/\bevent\b/, "other-event")
obligation("No two declared events can reverse", "(and #{direct} #{other} (< event other-event))", "(< site other-site)")

# Source facts (physical declarations, target bodies and owner tables)
# are exercised by method_history_spec. Here a present table has an
# identity; an absent table is a separate case in the production branch.
record = source("infer_reuse/source_record")
interpreter = source("macros/interpreter")
dispatch_methods = source("macros/methods")
required(source("semantic/top_level_visitor"), ':method_added, node, Call.new("method_added", node).at(node)', "hook argument")
required(interpreter, "when \"@def\"\n@last = @def || NilLiteral.new", "current method")
required(interpreter, "when \"@caller\"\n@last = if call = @call\nArrayLiteral.map [call], &.itself", "caller alias")
required(dispatch_methods, "InferReuse.with_macro_body_reads(interpreter.@program.infer_reuse_record) { body }", "direct inspection")
required(dispatch_methods, "if MACRO_METHODS_WITHOUT_BODY.includes?(method)\nsuper\nelse\nInferReuse.with_macro_body_reads(interpreter.@program.infer_reuse_record) { super }", "direct comparison")
# A macro's copy starts with the lazy sentinel. Derive which accessor
# branch materializes it. The original may itself have a parser source.
syntax = source("syntax/ast")
required(methods, "dup.with_listed_body(InferReuse::ListedBody.new(self, record))", "listed copy")
required(methods, "@rare_fields = @rare_fields.try(&.dup)\ndrop_body(source)", "independent source")
required(methods, "ArrayLiteral.map(list_of_defs) { |entry| entry.for_macro_listing(record) }", "both list routes")
required(methods, "InferReuse.with_macro_body_reads(@record) { @original.body }", "producer access")
required(syntax, "self.lazy_body = source\n@body = LAZY_BODY", "install sentinel")
required(syntax, "@body = source.body_for(self)", "cache first read")
left_branch, right_branch = extract(syntax, /^body\.same\?\(LAZY_BODY\) \? (\w+) : (\w+)$/, "body accessor")
dispatch = {"materialize_lazy_body" => 1, "body" => 0}
puts "(declare-const slot Int)\n(declare-const sentinel Int)"
puts "(define-fun loads () Int (ite (= slot sentinel) #{dispatch.fetch(left_branch)} #{dispatch.fetch(right_branch)}))"
obligation("A first body read reaches the listing source", "(= slot sentinel)", "(= loads 1)")
obligation("A materialized body needs no new load", "(distinct slot sentinel)", "(= loads 0)")
required(record, "add_def_body_read(filename, a_def.name, location.line_number, ending.line_number)", "body coordinates")
required(source("semantic/method_missing"), "note_generated_method(owner)\nowner.add_def(a_def)", "synthesized method")
required(source("semantic/method_lookup"), "note_generated_method(change.type)\nchange.type.add_def change.def", "late copy")
required(retyper, "RecursiveStructChecker.new(program).run\n@kept.record.check_generated_methods", "post-inference check")
required(record, "if owners.any? { |owner| MethodListReplay.lists?(read.type, read.kind, owner) }\nraise Refusal.new(", "affected reader")
required(methods, "table.same?(owner.defs)", "backing table identity")
absent = extract(methods, /^table = type\.defs \|\| return (true|false)$/, "absent table").first
present = extract(methods, /^return (true|false) if type\.same\?\(owner\)$/, "same owner").first
scope = extract(methods, /^kind (!=|==) "methods" && type\.ancestors\.any\? \{ \|ancestor\| same_table\?\(ancestor, owner\) \}$/, "ancestor")[0]
puts "(declare-const direct-read Bool)\n(declare-const same-owner Bool)\n(declare-const available Bool)"
puts "(define-fun shares () Bool (ite same-owner #{present} (ite available (= i j) #{absent})))"
ancestor = scope == "!=" ? "(not direct-read)" : "direct-read"
obligation("A generic ancestor sees its backing declarations", "(and (not direct-read) available (= i j))", "(and #{ancestor} shares)")
obligation("Two absent tables imply no shared owner", "(and (not same-owner) (not available))", "(not shares)")
obligation("A direct read excludes ancestor-only changes", "direct-read", "(not #{ancestor})")
obligation("A newly synthesized method invalidates its own reader", "same-owner", "shares")

# Translate both interval guards. A skipped interval cannot overlap the
# recorded body, even at the last source line.
%w[changed removed].each do |kind|
  match = /next if read\.last_line (<|<=) #{kind}\.old_(?:first_)?line \|\| #{kind}\.old_last_line(?: \+ (\d+))? (<|<=) read\.first_line/
  before, pad, after = extract(retyper, match, "#{kind} source range")
  skip = "(or (#{before} j old) (#{after} (+ size #{pad || 0}) i))"
  facts = "(and (<= 1 i) (<= i j) (<= 1 old) (<= old size) (<= old j) (<= i size))"
  puts "(define-fun skip-changed () Bool #{skip})" if kind == "changed"
  obligation("An emitted body cannot skip a #{kind} line", facts, "(not #{skip})")
end

# The Crystal walk demonstrates which expressions reach the getter and
# what they print. Here that classification is an input. Derive whether
# the expansion supplies a consumer, the getter records a physical source,
# and an overlapping edit reaches the refusal. Test the observation even
# if a second, independent hook guard would also force a fresh check.
rows = File.readlines(File.expand_path("../spec/compiler/infer_reuse/macro_body_cases.tsv", __dir__))
           .reject { |line| line.start_with?("#") }.map { |line| line.chomp.split("\t") }
abort "invalid observation row" unless rows.all? { |row| row.size == 4 }
parts = rows.group_by(&:first)
routes, operations, states = parts.fetch("route"), parts.fetch("operation"), parts.fetch("state")
headers = extract(dispatch_methods, /MACRO_METHODS_WITHOUT_BODY = \{\n(.*?)\n\}/m, "header methods").first.scan(/"([^"]+)"/).flatten
abort "unproved header operation" unless headers == operations.select { |row| row[2] == "header" }.map { |row| row[1] }
required(syntax, "def_equals_and_hash @name, @args, body, receiver", "method equality")
required(record, "if source = a_def.lazy_body.as?(ListedBody)\na_def = source.original\nend", "cached declaration")
required(record, "elsif location && ending && filename.is_a?(String) && ending.filename == filename", "same document")
required(record, 'block("a macro read the body of method', "missing source")
required(retyper, "next unless read.filename == edit.filename", "edited document")
required(methods, "previous = fiber.crystal_macro_body_reads\nbegin\nfiber.crystal_macro_body_reads = record\nyield\nensure\nfiber.crystal_macro_body_reads = previous", "restore caller")

forms = {}
expansions = source("macros/macros").split(/^def expand_macro\(/).drop(1)
abort "expected named and inline expansion" unless expansions.size == 2
expansions.each do |body|
  form = {"a_macro" => "named", "node" => "inline"}.fetch(body.split(":").first.strip)
  required(body, "record = infer_reuse_record", form)
  arg = extract(body, /InferReuse.with_macro_body_reads\((record|nil)\) do\ninterpreter = MacroInterpreter.new/, form).first
  required(body, ".accept interpreter\noutput = interpreter.to_s\n{output, interpreter.macro_expansion_pragmas}\nend", form)
  forms[form] = arg == "record"
end
gate = extract(methods, /^def body : ASTNode\nif record = Fiber\.current\.crystal_macro_body_reads\nrecord\.note_body_read\(self, "body", location\)(?: if (true|false))?\nend\nprevious_def\nend$/, "method reader").first
puts "(define-fun observes ((consumer Bool) (reached Bool)) Bool (and consumer reached #{gate || 'true'}))"
absent_hook = extract(methods, /^def body_independent_of_hooks\? : Bool\n(!?)hook_expansions\.nil\?\nend$/, "hook presence").first
allows = absent_hook.empty? ? "(not hooked)" : "hooked"
puts "(declare-const hooked Bool)"
%w[check_eligible removable_instances].each do |caller|
  body = retyper.split("private def #{caller}(", 2).fetch(1).split("private def ", 2).first
  guard = extract(body, /^refuse.call\("runs a method_added hook"\) (if|unless) program_def.body_independent_of_hooks\?$/, caller).first
  refusal = guard == "unless" ? "(not #{allows})" : allows
  obligation("#{caller} rejects a present hook even if empty", "hooked", refusal)
  obligation("#{caller} leaves an absent hook eligible", "(not hooked)", "(not #{refusal})")
end
obligation("An inactive evaluation records nothing", "true", "(not (observes false true))")

# Nested compilation reads the helper's own methods. Its caller stays
# active before the compilation and returns on both success and error.
helpers = parts.fetch("helper")
pairs = helpers.map { |row| row.last(2) }
abort "missing or duplicate helper transition" unless pairs == %w[cold warm].product(%w[live saved])
# Inventory the joined source, including the editor path above macro_compile.
# A new compiler entry must account for both the user and the helper.
macros = source("macros/macros")
compiler = source("compiler")
calls = macros.scan(/\bhost_compiler\s*\.\s*((?:compile|build)\w*)/).flatten
abort "unaccounted host compilation: #{calls.inspect}" unless calls.sort == %w[compile compile_configure_program]
required(macros, "result = host_compiler.compile Compiler::Source.new(filename, source), executable_path\nFile.open(recorded_requires_path", "native helper")
required(macros, "return run_frontend_helper(filename, args) if frontend_check?", "editor helper dispatch")
required(macros, "compile_frontend_helper(source, output)\nexecute_macro_helper(output, args)", "editor helper execution")
required(macros, "host_compiler.compile_configure_program(source, output) do |child|\nchild.frontend_check = true\nchild.enforce_frontend_input_limits = true\nend\nensure\n@host_compiler = nil\nVirtualFile.current_program_files = @program.virtual_files", "editor helper cleanup")
required(compiler, "compile_configure_program(source, output_filename) { }", "native helper delegates to configured compilation")
%w[compile build].each do |entry|
  call = "#{entry}_with_cache(source, output_filename)"
  call += " { |program| yield program }" if entry == "compile"
  required(compiler, "with_compilation_scope do\n#{call}\nend", "#{entry} isolates its reader")
  invocations = compiler.scan(/\b#{entry}_with_cache\s*\(/)
  abort "unaccounted #{entry} cache entry" unless invocations.size == 2 # one definition and one call
end
consumer = extract(compiler, /^private def with_compilation_scope\(.*\nInferReuse\.with_macro_body_reads\((nil|Fiber\.current\.crystal_macro_body_reads)\) do\nif straight_through\?\nCacheDir\.instance\.with_throwaway_directory \{ yield \}\nelse\nyield\nend\nend\nend$/, "nested compilation scope").first
hit = extract(macros, /^if can_reuse_previous_compilation\?.*\n(return )?CompiledMacroRun\.new\(executable_path, time\.elapsed, true\)$/, "cached helper").first
restore = extract(methods, /^ensure\nfiber\.crystal_macro_body_reads = (previous|record|nil)$/, "helper scope exit").first
puts "(declare-const outer Bool)"
helpers.each do |_, rule, cache, route|
  builds = cache == "cold" || !hit
  inner = consumer == "nil" ? "false" : "outer"
  after = builds && restore != "previous" ? inner : "outer"
  sees_helper = "(observes #{inner} #{builds})"
  obligation("#{rule} | #{cache} | #{route}", "outer",
             "(and (= #{builds} #{cache == 'cold'}) (not #{sees_helper}) (observes #{after} true))")
end

# A missing file fails before the first compilation. All three editor cases
# then retry with new bytes, and the synthetic route uses the build API.
editor = parts.fetch("frontend")
third = parts.fetch("synthetic")
abort "missing or duplicate editor transition" unless editor.map { |row| row[2] } == %w[success failure missing]
abort "missing or duplicate build lifetime" unless third.map { |row| row[2] } == %w[ordinary temporary]
(editor + third).each do |route, rule, event, _|
  first_build = event != "missing"
  retry_build = route == "frontend"
  inner = consumer == "nil" ? "false" : "outer"
  after = restore == "previous" ? "outer" : inner
  obligation("#{rule} | #{event}", "outer",
             "(and (not (observes #{inner} #{first_build})) (not (observes #{inner} #{retry_build})) (observes #{after} true))")
end

# Use the same symbolic source intervals as the production overlap test.
# An edit of a declaration head takes a different path through FileEdit.
# At every state verify the new read, including after each undo.
overlap = "(and (<= 1 i) (<= i j) (<= 1 old) (<= old size) (<= old j) (<= i size))"
routes.product(operations).each do |route, op|
  reached = {"body" => true, "header" => false}.fetch(op[2])
  read = "(observes #{forms.fetch(route[2])} #{reached})"
  states.each_with_index do |state, index|
    previous = states.fetch([index - 1, 0].max)
    body_edit = previous[2] == state[2] && previous[3] != state[3]
    observed = reached ? read : "(not #{read})"
    effect = body_edit && reached ? "(and #{read} (not skip-changed))" : "true"
    obligation("Body walk | #{route[1]} | #{op[1]} | #{state[1]}", overlap, "(and #{observed} #{effect})")
  end
end

# The prefix is the count of retained and inserted definitions so far.
# Constrain only incoming counts. Compute the next cursor from the code.
prefix = "(and (length old) (length added) (length (+ old added))
           (<= 0 kept) (<= kept old) (<= 0 read) (<= read added)
           (= size (+ old read)) (= position (+ kept read)))"
next_pos = "(+ position #{advance})"
cursor_max = (1 << Integer(width)) - 1
obligation("A retained slot exists and advances by one", "(and #{prefix} (< kept old))",
           "(and (< position size) (= #{next_pos} (+ kept 1 read)) (<= #{next_pos} size) (<= #{next_pos} #{cursor_max}))")
obligation("A new slot preserves the prefix and fits", "(and #{prefix} (< read added))",
           "(and (<= position size) (length (+ size 1)) (= #{next_pos} (+ kept read 1)) (<= #{next_pos} (+ size 1)) (<= #{next_pos} #{cursor_max}))")
obligation("Exhaustion checks all slots", "(and #{prefix} (>= kept old) (>= read added))", "(= position size)")
obligation("Each existing observation consumes one read", "(and (length n) (<= 0 i) (< i n))",
           "(and (= (+ i #{consume}) (+ i 1)) (<= (+ i #{consume}) n) (<= (+ i #{consume}) #{(1 << Integer(read_width)) - 1}))")
puts "(exit)"
