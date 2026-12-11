# Process utils are helper programs for testing process spawn behaviour.
# They are defined in spec/support/process-utils.cr which
# we require here in order to build them into the spec executable.
# We then call the spec executable with "pu" as first argument followed
# by the command name.

require "./process-utils-exe.cr"

module ProcessUtils
  EXE = Process.executable_path.not_nil!
end
