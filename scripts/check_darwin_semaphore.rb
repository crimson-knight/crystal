# frozen_string_literal: true

# Run in the checkout on Darwin after building .build/crystal.
# --check verifies the two input values of each independent bit, for CI.
# The default also emits the same questions for a symbolic prior flag word.
require "tmpdir"

def require_rule(condition, rule)
  abort rule unless condition
end

check_only = ARGV == ["--check"]
require_rule(check_only || ARGV.empty?, "expected --check or no arguments")
root = File.expand_path("..", __dir__)
require_rule(RUBY_PLATFORM.include?("darwin") && File.executable?(File.join(root, ".build/crystal")),
             "run with a built checkout compiler on Darwin")

# Observe both real thread initializers and inject a refusal at each step
# of the same acquisition routine. A new executable makes the observation
# sensitive to edits in the runtime, even with an older compiler binary.
rows = Dir.mktmpdir("semaphore-proof") do |dir|
  trace = File.join(dir, "wait.tsv")
  runner = File.join(dir, "test")
  env = {"CRYSTAL_PATH" => "lib:#{root}/src", "CRYSTAL_CACHE_DIR" => File.join(dir, "cache")}
  args = %w[bin/crystal build --no-debug --error-on-warnings --threads 1 spec/std/thread_spec.cr spec/std/thread/darwin_semaphore_spec.cr]
  require_rule(system(env, *args, "-o", runner, chdir: root, out: $stderr),
               "build the wait-handle walk, preserving the input flag word")
  require_rule(system({"CRYSTAL_WAIT_PROOF" => trace}, runner, "--no-color", "--verbose", chdir: root, out: $stderr),
               "initialize the main and worker handles through the private acquisition path")
  File.readlines(trace).map { |line| line.chomp.split("\t", -1) }
end

# These are expectations about the observed states, independent of the
# order in which the examples ran. Each transition is checked in the specs.
roles = %w[false true]
failures = %w[None Open Unlink Read Write]
require_rule(rows.map { |row| row.first(2) }.sort == roles.product(failures).sort,
             "each startup and worker path has a success and all four refusals")
published = {}
rows.each do |worker, failure, fd, events, expression|
  rule = "#{worker == 'true' ? 'Worker' : 'Bootstrap'} #{failure}"
  steps = events.split(",")
  locked = worker == "true"
  require_rule(steps.shift == "lock", "#{rule}: lock before opening") if locked
  require_rule(steps.pop == "publish", "#{rule}: publish only on success") if failure == "None"
  require_rule(steps.pop == "unlock", "#{rule}: release the lock after cleanup") if locked
  require_rule(steps.shift == "open:2560", "#{rule}: open with O_CREAT and O_EXCL")
  if failure == "Open"
    require_rule(fd == "-" && steps.empty?, "#{rule}: failed acquisition owns nothing")
  else
    require_rule(fd.match?(/\A\d+\z/), "#{rule}: require the acquired descriptor")
    require_rule(steps.pop == "close", "#{rule}: close on a failed operation") unless failure == "None"
    require_rule(steps.shift == "unlink", "#{rule}: unlink before reading flags")
    require_rule(steps.shift == "read:#{fd}", "#{rule}: read the acquired descriptor") unless failure == "Unlink"
    if %w[None Write].include?(failure)
      require_rule(steps.shift == "write:#{fd}", "#{rule}: configure the same descriptor")
      published[worker] = expression if failure == "None"
    end
    require_rule(steps.empty?, "#{rule}: no extra transition")
  end
end

# The recording implementation carried this expression through the real
# operation. Only a bitwise operation on the input and one mask is modeled.
puts "(set-logic QF_BV)\n(declare-const prior (_ BitVec 32))" unless check_only
roles.each do |worker|
  path = worker == "true" ? "Worker" : "Bootstrap"
  word = published.fetch(worker)
  match = word.match(/\A\((bvor|bvand|bvxor) prior \(_ bv(\d+) 32\)\)\z/)
  require_rule(match, "#{path}: a published handle updates the prior flags")
  op = {"bvor" => :|, "bvand" => :&, "bvxor" => :^}.fetch(match[1])
  mask = Integer(match[2])
  require_rule(mask.between?(0, 0xffffffff), "#{path}: a descriptor word has 32 bits")
  if check_only
    32.times do |bit|
      [0, 1].each do |prior|
        value = prior.public_send(op, mask[bit])
        require_rule(value == (bit.zero? ? 1 : prior), "#{path}: close on exec and preserve bit #{bit}")
      end
    end
  else
    {"closes on exec" => "(distinct (bvand #{word} #x00000001) #x00000001)",
     "preserves unrelated flags" => "(distinct (bvand #{word} #xfffffffe) (bvand prior #xfffffffe))"}.each do |rule, violation|
      puts %((echo "#{path} #{rule}")\n(push)\n(assert #{violation})\n(check-sat)\n(pop))
    end
  end
end
puts(check_only ? "Verified 10 wait-handle paths and 128 descriptor-bit cases" : "(exit)")
