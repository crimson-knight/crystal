#!/usr/bin/env bash
#
# Test for scripts/choose_macos_jobs.sh. It builds a fixture git
# history, makes one pull request branch per case, and checks the decision the
# script prints for it, with the native binding list read from fork-ci.yml:
#
#   run    LibC for Darwin; the unix system layer and the shared system files;
#          LLVM's C++ extension; the event loop; fiber context switching; the
#          compiler's target, ABI, linker and loader code; an OS-calling
#          compiler file; the target triple (config.cr and its spec), the
#          platform flags (semantic/flags.cr), dsymutil (object_stage.cr); a
#          native spec; a file renamed into src/lib_c; a file renamed out of
#          src/lib_c; a LibC file deleted; a std file that declares a C
#          library (`lib Name`, `@[Link(...)]`, indented in a macro branch, a
#          one-line lib, `private lib`, `lib {{...}}` from a macro, `@[Link`
#          after other text on its line); a C-ABI `fun` definition, with or
#          without `@[CallConvention]`; inline `asm(`; a file whose C library
#          declaration is removed; a new binding file; an edit anywhere in a
#          file that branches on `flag?(:darwin)`, :macos, :apple, :bsd or
#          :unix (symbol or string), `has_flag?("darwin")`, `.macos?`,
#          `.apple?` or `.darwin?` (the codegen sites in fun.cr and
#          main_parts.cr, command.cr's macro branch); a file whose platform
#          branch is removed; a branch on any other operating system (an edit
#          in the `else` of `flag?(:linux)`, `unless flag?(:win32)`,
#          `has_flag?("linux")`); `flag? :darwin` without parentheses; a
#          `flag?(` call split across lines; a `skip_file` that keeps macOS
#          (`|| flag?(:darwin)`, `flag?(:aarch64) && !flag?(:win32)`); a
#          Linux-only `skip_file` removed; a `skip_file` condition that is
#          not a plain list of `flag?` terms (`unless ! flag?(:win32)`,
#          `unless !(... && ...)`, `== false`, a ternary, `if ! flag?(:darwin)`,
#          `if !(flag?(:darwin))`); a spec file that branches on an
#          operating system (`flag?(:darwin)`, `unless flag?(:win32)`,
#          `target.macos?`); native code after a string that holds
#          ` # `; a byte that is not UTF-8; `#0` and `#{...}` beside code;
#          the Makefile, bin/, the workflow, its scripts; the nightly macOS
#          workflow (macos.yml); the Objective-C bridge and macOS app samples;
#          the Mach-O object patcher and its spec; dsymutil cleanup and its
#          spec; the aarch64 big number assembly; the call stack spec; the
#          aarch64 C ABI spec; LibC for iOS;
#          a push, a workflow_dispatch, a pull_request_target, a schedule, an
#          empty event name
#   skip   a pure std change (src/string.cr and its spec); a sample outside
#          samples/cross_platform; src/pointer.cr
#          (#153); a compiler semantic change; compiler codegen outside the
#          native files (codegen.cr); spec/compiler outside the native specs;
#          a docs-only change; an empty change; the Windows and WASI system
#          code, even where it declares a C library; a std file that only
#          calls LibC, or mentions `lib` in other words; a std file that
#          mentions macOS in other words (`.macos_version`, a comment,
#          `fun_name`); a doc comment that shows `@[Link(...)]` or
#          `flag?(:darwin)`; a trailing comment that does; the compiler
#          printing `"asm("` as text; files macOS arm64 never compiles: a
#          Linux-only `skip_file` syscall file with `asm(`, an edit beside
#          one, a `skip_file if flag?(:darwin)` file, x86-64 assembly
#          (`x86_64_*.cr`, `i386-*.cr`); a spec file that names darwin
#          only in a comment; a spec file whose `skip_file` leaves out
#          macOS; a spec file that
#          declares a C library; codegen/targets/ (a directory, not a
#          target*.cr file); a docs-only pull request whose base branch
#          changed LibC after the branch point (the diff starts at the merge
#          base)
#   error  a pull request without a base or head commit, a head commit the
#          history lacks, an empty path list, a pattern the script cannot
#          read, a changed file whose contents git cannot read
#
# Run it from anywhere: scripts/test/choose_macos_jobs_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly CHOOSE="${REPO_ROOT}/scripts/choose_macos_jobs.sh"
readonly WORKFLOW="${REPO_ROOT}/.github/workflows/fork-ci.yml"

# The NATIVE_BINDING_PATHS block of the workflow's env: the lines after its
# key that are blank or indented deeper than the key.
workflow_native_binding_paths="$(awk '
  /^  NATIVE_BINDING_PATHS: >-$/ { reading = 1; next }
  reading && /^ {0,2}[^ ]/ { exit }
  reading { print }
' "${WORKFLOW}")"
readonly workflow_native_binding_paths
workflow_linux_arm_paths="$(awk '
  /^  LINUX_ARM_PATHS: >-$/ { reading = 1; next }
  reading && /^ {0,2}[^ ]/ { exit }
  reading { print }
' "$WORKFLOW")"
readonly workflow_linux_arm_paths
pattern_count="$(wc -w <<<"${workflow_native_binding_paths}" | tr -d ' ')"
if [[ "${pattern_count}" -lt 30 ]]; then
  echo "FAIL reading NATIVE_BINDING_PATHS from ${WORKFLOW}: ${pattern_count} patterns"
  exit 1
fi
echo "NATIVE_BINDING_PATHS from fork-ci.yml: ${pattern_count} patterns"

fixture_directory="$(mktemp -d "${TMPDIR:-/tmp}/choose-macos-jobs-test.XXXXXX")"
readonly fixture_directory
trap 'rm -rf "${fixture_directory}"' EXIT
readonly repository="${fixture_directory}/repository"

fixture_git() {
  git -C "${repository}" -c user.name=fixture -c user.email=fixture@example.invalid \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}

# write_file PATH: creates or changes a file of the fixture repository.
write_file() {
  mkdir -p "$(dirname "${repository}/$1")"
  echo "change $RANDOM $1" >>"${repository}/$1"
}

git -c core.hooksPath=/dev/null init -q -b main "${repository}"
for path in src/prelude.cr src/pointer.cr src/string.cr spec/std/string_spec.cr \
  src/lib_c/aarch64-darwin/c/stdlib.cr src/compiler/crystal/program.cr \
  src/compiler/crystal/semantic/main_visitor.cr src/compiler/crystal/codegen/codegen.cr \
  doc/guide.md README.md tools/helper.cr .github/workflows/fork-ci.yml \
  .github/workflows/linux.yml; do
  write_file "${path}"
done
mkdir -p "${repository}/src/big"
printf 'lib LibGMP\n  fun init = __gmpz_init\nend\n' >"${repository}/src/big/lib_gmp.cr"
# Files whose platform branch is not on the lines a pull request changes.
mkdir -p "${repository}/src/math" "${repository}/src/compiler/crystal/codegen"
printf 'module Math\n  {%% if flag?(:darwin) %%}\n    SYMBOL = "_cos"\n  {%% else %%}\n    SYMBOL = "cos"\n  {%% end %%}\nend\n' \
  >"${repository}/src/math/math.cr"
printf 'if @program.has_flag?("windows")\n  a\nelsif @program.has_flag?("darwin") || @program.has_flag?("solaris")\n  b\nend\n' \
  >"${repository}/src/compiler/crystal/codegen/main_parts.cr"
printf '{%% if flag?(:darwin) %%}\n  LINKER = "ld64"\n{%% end %%}\n' >"${repository}/src/compiler/crystal/command.cr"
mkdir -p "${repository}/src/crystal" "${repository}/src/syscall"
printf 'X = 0\n{%% if flag?(:linux) %%}\n  Y = "epoll"\n{%% else %%}\n  Y = "kqueue"\n{%% end %%}\n' >"${repository}/src/crystal/poller.cr"
printf '{%% skip_file unless flag?(:linux) && flag?(:aarch64) %%}\n\nasm("svc #0")\n' >"${repository}/src/syscall/aarch64-linux.cr"
printf 'if target.macos?\n  version = sdk_version\nend\n' >"${repository}/src/compiler/crystal/target_triple.cr"
fixture_git add -A
fixture_git commit -q -m base
base_sha="$(fixture_git rev-parse HEAD)"

failure_count=0
case_count=0

# expect_decision EXPECTED DESCRIPTION EVENT_NAME BASE_SHA HEAD_SHA [NATIVE_BINDING_PATHS]
#
# EXPECTED is run, skip, or error (exit status 2 and nothing on stdout).
expect_decision() {
  local expected="$1" description="$2" output status=0
  local paths="${workflow_native_binding_paths}"
  if [[ "$#" -ge 6 ]]; then paths="$6"; fi
  case_count=$((case_count + 1))
  output="$(cd "${repository}" && EVENT_NAME="$3" BASE_SHA="$4" HEAD_SHA="$5" \
    NATIVE_BINDING_PATHS="${paths}" "${CHOOSE}" 2>/dev/null)" || status=$?
  if [[ "${expected}" == error ]]; then
    if [[ "${status}" == 2 && -z "${output}" ]]; then
      echo "ok   ${description}: refused"
    else
      echo "FAIL ${description}: exit ${status}, printed '${output}', expected a refusal"
      failure_count=$((failure_count + 1))
    fi
  elif [[ "${status}" != 0 ]]; then
    echo "FAIL ${description}: exit ${status}"
    failure_count=$((failure_count + 1))
  elif [[ "${output}" != "${expected}" ]]; then
    echo "FAIL ${description}: decided ${output}, expected ${expected}"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description}: ${output}"
  fi
}

# pull_request NAME COMMAND...: a branch from the base commit, with one
# commit made by COMMAND run in the fixture repository; prints its head.
pull_request() {
  local name="$1"
  shift
  fixture_git checkout -q -b "${name}" "${base_sha}"
  (cd "${repository}" && "$@")
  fixture_git add -A
  fixture_git commit -q --allow-empty -m "${name}"
  fixture_git rev-parse HEAD
}

change() {
  local path
  for path in "$@"; do write_file "${path}"; done
}

expect_pull_request() {
  local expected="$1" description="$2" head_sha
  shift 2
  head_sha="$(pull_request "case-${case_count}" "$@")"
  expect_decision "${expected}" "${description}" pull_request "${base_sha}" "${head_sha}"
}

# put_file PATH TEXT: writes TEXT (printf format) as the whole file.
put_file() {
  mkdir -p "$(dirname "$1")"
  # shellcheck disable=SC2059 # TEXT is a printf format on purpose.
  printf "$2" >"$1"
}

# Pull requests that change native bindings.
expect_pull_request run "LibC for Darwin" change src/lib_c/aarch64-darwin/c/stdlib.cr
expect_pull_request run "the unix system layer" change src/crystal/system/unix/file.cr
expect_pull_request run "a shared system file (src/crystal/system/*.cr)" change src/crystal/system/file.cr
expect_pull_request run "LLVM's C++ extension" change src/llvm/ext/llvm_ext.cc
expect_pull_request run "the kqueue event loop" change src/crystal/event_loop/kqueue.cr
expect_pull_request run "fiber context switching on aarch64" change src/fiber/context/aarch64-generic.cr
expect_pull_request run "the compiler's target code" change src/compiler/crystal/codegen/target.cr
expect_pull_request run "the C ABI for aarch64" change src/compiler/crystal/codegen/abi/aarch64.cr
expect_pull_request run "the linker invocation (link.cr)" change src/compiler/crystal/codegen/link.cr
expect_pull_request run "the linker command (compiler.cr)" change src/compiler/crystal/compiler.cr
expect_pull_request run "the unix library loader" change src/compiler/crystal/loader/unix.cr
expect_pull_request run "the build server's fork and socket" change src/compiler/crystal/infer_reuse/server.cr
expect_pull_request run "a native spec (the C ABI specs)" change spec/compiler/codegen/c_abi/c_abi_spec.cr
expect_pull_request run "a file renamed into src/lib_c" git mv tools/helper.cr src/lib_c/aarch64-darwin/c/helper.cr
expect_pull_request run "a LibC file renamed out of src/lib_c" git mv src/lib_c/aarch64-darwin/c/stdlib.cr tools/stdlib.cr
expect_pull_request run "a LibC file deleted" git rm -q src/lib_c/aarch64-darwin/c/stdlib.cr
expect_pull_request run "a std file that declares a C library (lib_gmp.cr)" change src/big/lib_gmp.cr
expect_pull_request run "a C library declaration removed" put_file src/big/lib_gmp.cr '# gone\n'
expect_pull_request run "a new file with an @[Link] annotation" put_file src/zlibish/lib.cr '@[Link("z")]\nlib LibZish\nend\n'
expect_pull_request run "a lib declaration indented in a macro branch" put_file src/process/where.cr '{%% if flag?(:darwin) %%}\n  lib LibC\n    fun where : Int32\n  end\n{%% end %%}\n'
expect_pull_request run "a lib declaration with a trailing comment" put_file src/term.cr 'lib LibTerm # the terminal\nend\n'
expect_pull_request run "the target triple (config.cr)" change src/compiler/crystal/config.cr
expect_pull_request run "the target triple's spec (config_spec.cr)" change spec/compiler/config_spec.cr
expect_pull_request run "the platform flags (semantic/flags.cr)" change src/compiler/crystal/semantic/flags.cr
expect_pull_request run "dsymutil after the link (object_stage.cr)" change src/compiler/crystal/object_stage.cr
expect_pull_request run "a one-line lib" put_file src/oneline.cr 'lib LibFoo; fun f : Int32; end\n'
expect_pull_request run "a private lib" put_file src/private_lib.cr 'private lib LibHidden\nend\n'
expect_pull_request run "a lib a macro generates (lib {{...}})" put_file src/macro_lib.cr '{%% for name in %%w(LibA) %%}\n  lib {{name.id}}\n  end\n{%% end %%}\n'
expect_pull_request run "@[Link] after {% begin %} on one line" put_file src/begin_link.cr '{%% begin %%}@[Link("foo")] lib {{"LibFoo".id}}; fun f : Int32; end{%% end %%}\n'
expect_pull_request run "a top-level C-ABI fun definition" put_file src/crystal/thing.cr 'fun __crystal_thing(x : Int32) : Int32\n  x\nend\n'
expect_pull_request run "a fun with @[CallConvention]" put_file src/crystal/stdcall.cr '@[CallConvention("X86_StdCall")]\nfun __crystal_stdcall(x : Int32) : Int32\n  x\nend\n'
expect_pull_request run "an @[CallConvention] annotation on its own" put_file src/crystal/conv.cr '@[CallConvention("X86_StdCall")]\n'
expect_pull_request run "inline assembly (asm()" put_file src/crystal/limbs.cr 'def clear\n  asm("mov x18, #0" ::: "x18" : "volatile")\nend\n'
expect_pull_request run "an edit inside a Darwin macro branch (math.cr)" change src/math/math.cr
expect_pull_request run "a Darwin macro branch removed" put_file src/math/math.cr 'module Math\n  SYMBOL = "cos"\nend\n'
expect_pull_request run "flag?(:macos)" put_file src/flag_macos.cr '{%% if flag?(:macos) %%}\n  X = 1\n{%% end %%}\n'
expect_pull_request run "flag?(:apple)" put_file src/flag_apple.cr '{%% if flag?(:apple) %%}\n  X = 1\n{%% end %%}\n'
expect_pull_request run "flag?(:bsd)" put_file src/flag_bsd.cr '{%% if flag?(:bsd) || flag?(:linux) %%}\n  X = 1\n{%% end %%}\n'
expect_pull_request run "flag?(:unix)" put_file src/flag_unix.cr '{%% unless flag?(:unix) %%}\n  X = 1\n{%% end %%}\n'
expect_pull_request run "flag?(\"darwin\") as a string" put_file src/flag_string.cr '{%% if flag?("darwin") %%}\n  X = 1\n{%% end %%}\n'
expect_pull_request run "has_flag?(\"darwin\") in codegen (fun.cr)" put_file src/compiler/crystal/codegen/fun.cr 'unless @program.has_flag?("darwin") && name.starts_with?("__crystal_personality")\n  a\nend\n'
expect_pull_request run "an edit beside has_flag?(\"darwin\") (main_parts.cr)" change src/compiler/crystal/codegen/main_parts.cr
expect_pull_request run "an edit beside command.cr's Darwin macro branch" change src/compiler/crystal/command.cr
expect_pull_request run "an edit beside target.macos?" change src/compiler/crystal/target_triple.cr
expect_pull_request run "target.apple?" put_file src/compiler/crystal/apple.cr 'flags.add "apple" if target.apple?\n'
expect_pull_request run "target.darwin?" put_file src/compiler/crystal/darwin.cr 'return if target.darwin?\n'
expect_pull_request run "an edit in the else of flag?(:linux)" change src/crystal/poller.cr
expect_pull_request run "unless flag?(:win32)" put_file src/flag_win32.cr '{%% unless flag?(:win32) %%}\n  X = 1\n{%% end %%}\n'
expect_pull_request run "has_flag?(\"linux\") in the compiler" put_file src/compiler/crystal/linux.cr 'return if @program.has_flag?("linux")\n'
expect_pull_request run "a std file that branches only on Linux or Windows" put_file src/flag_linux.cr '{%% if flag?(:linux) %%}\n  X = 1\n{%% elsif flag?(:win32) %%}\n  X = 2\n{%% end %%}\n'
expect_pull_request run "flag? :darwin without parentheses" put_file src/flag_bare.cr '{%% if flag? :darwin %%}\n  X = 1\n{%% end %%}\n'
expect_pull_request run "a flag?( call split across lines" put_file src/flag_split.cr '{%% if flag?(\n     :darwin) %%}\n  X = 1\n{%% end %%}\n'
expect_pull_request run "a skip_file that keeps macOS (|| flag?(:darwin))" put_file src/crystal/arc4.cr '{%% skip_file unless flag?(:bsd) || flag?(:darwin) %%}\nfun arc4 : Int32\n  0\nend\n'
expect_pull_request run "a skip_file that keeps macOS arm64 (aarch64 && !win32)" put_file src/crystal/ctx.cr '{%% skip_file unless flag?(:aarch64) && !flag?(:win32) %%}\nasm("mov x0, x1")\n'
expect_pull_request run "a Linux-only skip_file removed" put_file src/syscall/aarch64-linux.cr 'asm("svc #0")\n'
expect_pull_request run "skip_file unless ! flag?(:win32)" put_file src/crystal/sf1.cr '{%% skip_file unless ! flag?(:win32) %%}\nasm("nop")\n'
expect_pull_request run "skip_file unless !(... && ...)" put_file src/crystal/sf2.cr '{%% skip_file unless !(flag?(:linux) && flag?(:x86_64)) %%}\nasm("nop")\n'
expect_pull_request run "skip_file unless flag?(:linux) == false" put_file src/crystal/sf3.cr '{%% skip_file unless flag?(:linux) == false %%}\nasm("nop")\n'
expect_pull_request run "skip_file unless a ternary" put_file src/crystal/sf4.cr '{%% skip_file unless flag?(:linux) ? false : true %%}\nasm("nop")\n'
expect_pull_request run "skip_file if ! flag?(:darwin)" put_file src/crystal/sf5.cr '{%% skip_file if ! flag?(:darwin) %%}\nasm("nop")\n'
expect_pull_request run "skip_file if !(flag?(:darwin))" put_file src/crystal/sf6.cr '{%% skip_file if !(flag?(:darwin)) %%}\nasm("nop")\n'
expect_pull_request run "asm( after a string that holds ' # '" put_file src/crystal/hash_in_string.cr 'x = "a # b"; asm("nop")\n'
expect_pull_request run "a Darwin branch after a string that holds ' # '" put_file src/crystal/puts_hash.cr 'LibC.puts(" # "); {%% if flag?(:darwin) %%}\n{%% end %%}\n'
expect_pull_request run "a byte that is not UTF-8 before a Darwin branch" put_file src/crystal/bytes.cr 'X = "\377" # one byte\n{%% if flag?(:darwin) %%}\n{%% end %%}\n'
expect_pull_request run "#0 and #{...} beside code stay" put_file src/crystal/interp.cr 'x = "#{y}" # note\nasm("mov x18, #0")\n'
expect_pull_request run "the Makefile" change Makefile
expect_pull_request run "bin/crystal" change bin/crystal
expect_pull_request run "the workflow" change .github/workflows/fork-ci.yml
expect_pull_request run "the compiler installer" change scripts/install_fork_compiler.sh
expect_pull_request run "the WasmGC tools installer" change scripts/wasm32-tools.sh
expect_pull_request run "the macOS compiler link check" change scripts/check_macos_compiler_links.sh
expect_pull_request run "the spec group runner" change scripts/run_fork_spec_group.sh
expect_pull_request run "the shared incremental worker" change scripts/run_fork_incremental.py
expect_pull_request run "the per-file guard" change scripts/check_spec_group_files_ran.sh
expect_pull_request run "a script test the workflow runs" change scripts/test/new_test.sh
expect_pull_request run "the nightly macOS workflow" change .github/workflows/macos.yml
expect_pull_request run "the macOS decision script" change scripts/choose_macos_jobs.sh
expect_pull_request run "the prepared toolchain verifier" change scripts/macos_toolchain.rb
expect_pull_request run "the same-build LLVM extension" change scripts/mac_extension.rb
expect_pull_request run "the Objective-C bridge sample" change samples/cross_platform/objc_bridge.c
expect_pull_request run "the macOS app sample" change samples/cross_platform/macos_app.cr
expect_pull_request run "the Mach-O and ELF object patcher" change src/compiler/crystal/codegen/line_patch_object.cr
expect_pull_request run "the object patcher's spec" change spec/compiler/codegen/line_patch_spec.cr
expect_pull_request run "dsymutil cleanup (temp_executable.cr)" change src/compiler/crystal/temp_executable.cr
expect_pull_request run "the dsymutil spec" change spec/compiler-cli/crystal-build-dsymutil_spec.cr
expect_pull_request run "dsymutil in crystal spec (command/spec.cr)" change src/compiler/crystal/command/spec.cr
expect_pull_request run "the compiler spec (dsymutil cases)" change spec/compiler/compiler_spec.cr
expect_pull_request run "the aarch64 big number assembly" change src/crystal/big_num/limbs_aarch64.cr
expect_pull_request run "the call stack spec (Mach-O and DWARF)" change spec/std/exception/call_stack_spec.cr
expect_pull_request run "the aarch64 C ABI spec" change spec/compiler/codegen/abi/aarch64_spec.cr
expect_pull_request run "LibC for iOS" change src/lib_c/aarch64-ios/c/stdlib.cr
expect_pull_request run "a spec file that branches on Darwin" put_file spec/std/darwin_spec.cr '{%% if flag?(:darwin) %%}\n  X = 1\n{%% end %%}\n'
expect_pull_request run "a spec file with a pending on Windows (macOS runs the else)" put_file spec/std/pending_win_spec.cr 'pending_win32 "x" { }\n{%% unless flag?(:win32) %%}\n  it "y" { }\n{%% end %%}\n'
expect_pull_request run "a compiler-cli spec that branches on target.macos?" put_file spec/compiler-cli/handoff_spec.cr 'if target.macos?\n  check_dsym\nend\n'

# Pull requests that change none.
expect_pull_request skip "a pure std change (src/string.cr and its spec)" change src/string.cr spec/std/string_spec.cr
expect_pull_request skip "src/pointer.cr (#153)" change src/pointer.cr
expect_pull_request skip "src/prelude.cr" change src/prelude.cr
expect_pull_request skip "a compiler semantic change" change src/compiler/crystal/semantic/main_visitor.cr
expect_pull_request skip "compiler codegen outside the native files (codegen.cr)" change src/compiler/crystal/codegen/codegen.cr
expect_pull_request skip "codegen/targets/ (a directory, not codegen/target*.cr)" change src/compiler/crystal/codegen/targets/x.cr
expect_pull_request skip "spec/compiler outside the native specs" change spec/compiler/semantic/def_spec.cr
expect_pull_request skip "a docs-only change" change doc/guide.md README.md
expect_pull_request skip "a sample outside cross_platform" change samples/fibonacci.cr
expect_pull_request skip "an empty change" true
expect_pull_request skip "the Windows system code" change src/crystal/system/win32/file.cr
expect_pull_request skip "Windows code that declares a C library" put_file src/crystal/system/win32/wmain.cr 'lib LibCrystalMain\nend\n'
expect_pull_request skip "WASI code that declares a C library" put_file src/crystal/system/wasi/lib_wasi.cr 'lib LibWasi\nend\n'
expect_pull_request skip "a std file that only calls LibC" put_file src/slice2.cr 'LibC.memcpy(a, b, n)\n'
expect_pull_request skip "a std file that says lib in other words" put_file src/notes.cr '# lib LibFoo is in a comment\nx = "lib"\nlibrary LibFoo\n'
expect_pull_request skip "a trailing comment that mentions flag?(:darwin)" put_file src/trailing.cr 'x = 2 # see flag?(:darwin)\ny = 3 # lib LibFoo, @[Link("z")], asm(\n'
expect_pull_request skip "a Linux-only skip_file syscall file with asm(" put_file src/syscall/x86_64-linux.cr '{%% skip_file unless flag?(:linux) && flag?(:x86_64) %%}\nasm("syscall")\n{%% if flag?(:darwin) %%}{%% end %%}\n'
expect_pull_request skip "an edit beside a Linux-only skip_file" change src/syscall/aarch64-linux.cr
expect_pull_request skip "a skip_file if flag?(:darwin) file" put_file src/crystal/not_mac.cr '# leaves macOS out\n{%% skip_file if flag?(:darwin) || flag?(:unix) %%}\nfun f : Int32\n  0\nend\n'
expect_pull_request skip "x86-64 assembly (x86_64_*.cr)" put_file src/crystal/vendor/beryl/crypto/x86_64_hash_instructions.cr 'macro sha\n  asm("sha256rnds2 %%xmm0, %%xmm1")\nend\n'
expect_pull_request skip "i386 assembly (i386-*.cr)" put_file src/crystal/i386-thing.cr 'asm("int 0x80")\n'
expect_pull_request skip "a std file that mentions macOS in other words" put_file src/macos_words.cr '# macOS and darwin? are fine here\nv = target.macos_version\nfun_name = "f"\n'
# shellcheck disable=SC2016 # the backticks are file text, not an expansion.
expect_pull_request skip "a doc comment that shows @[Link(...)] and flag?(:darwin)" put_file src/link_docs.cr '# `@[Link("pcre")]` looks up a shared library.\n  # {%% if flag?(:darwin) %%} in a comment\n'
expect_pull_request skip "the compiler printing asm( as text" put_file src/compiler/crystal/syntax/printer.cr '@str << "asm("\n'
expect_pull_request skip "a spec file that declares a C library" put_file spec/std/lib_spec.cr 'lib LibSpecOnly\nend\n'
expect_pull_request skip "a spec file that names darwin only in a comment" put_file spec/std/darwin_words_spec.cr '# flag?(:darwin) is in a comment\nit "runs" { }\n'
expect_pull_request skip "a spec file that skips macOS (skip_file unless flag?(:linux))" put_file spec/std/linux_only_spec.cr '{%% skip_file unless flag?(:linux) %%}\n{%% if flag?(:darwin) %%}{%% end %%}\n'
expect_pull_request skip "another workflow file" change .github/workflows/linux.yml
expect_pull_request skip "fork-ci.yml under another name" change .github/workflows/fork-ci.yml.orig

# A docs-only pull request whose base branch changed LibC after the branch
# point: the diff starts at the merge base, so the base's own change does not
# count.
docs_head_sha="$(pull_request late-base change doc/guide.md)"
fixture_git checkout -q -b moved-base "${base_sha}"
write_file src/lib_c/aarch64-darwin/c/stdlib.cr
fixture_git commit -q -am "base moves on"
moved_base_sha="$(fixture_git rev-parse HEAD)"
expect_decision skip "a docs-only pull request after the base changed LibC" \
  pull_request "${moved_base_sha}" "${docs_head_sha}"

# Events other than a pull request run every macOS job, without comparing commits.
expect_decision run "a push" push "" ""
expect_decision run "a workflow_dispatch" workflow_dispatch "" ""
expect_decision run "a pull_request_target" pull_request_target "" ""
expect_decision run "a schedule" schedule "" ""
expect_decision run "an empty event name" "" "" ""

# The producer, eight slices, and coverage must use the same architecture set.
check_linux_matrix() {
  local build test
  build="$(sed -n '/^  linux-build:$/,/^  linux:$/p' "$WORKFLOW")"
  test="$(sed -n '/^  linux:$/,/^  [a-z][-a-z0-9]*:$/p' "$WORKFLOW")"
  grep -Fqx '    needs: [macos-decision]' <<<"$build" &&
    grep -Fqx '    needs: [linux-build, macos-decision]' <<<"$test" &&
    grep -Fq 'arch: &linux-architectures ${{ fromJSON(needs.macos-decision.outputs.linux_arches' <<<"$build" &&
    grep -Fqx '        arch: *linux-architectures' <<<"$test" &&
    grep -Fqx '        part: [std, release-0of2, release-1of2, incremental, compiler-0of4, compiler-1of4, compiler-2of4, compiler-3of4]' <<<"$test" &&
    grep -Fqx '      linux_arches: ${{ steps.choose.outputs.linux_arches }}' "$WORKFLOW" &&
    grep -Fqx '          LINUX_ARCHES: ${{ needs.macos-decision.outputs.linux_arches }}' "$WORKFLOW" &&
    grep -Fq 'LINUX_ARCHES_OUTPUT="$GITHUB_OUTPUT" scripts/choose_macos_jobs.sh' "$WORKFLOW"
}

if ! check_linux_matrix; then
  echo "FAIL Linux matrix wiring"
  failure_count=$((failure_count + 1))
fi

expect_architectures() {
  local expected="$1" description="$2" event="$3" head="$4" status=0
  local file="$fixture_directory/arches" reason="$fixture_directory/reason" output
  : >"$file"
  case_count=$((case_count + 1))
  output="$(cd "$repository" && EVENT_NAME="$event" BASE_SHA="$base_sha" HEAD_SHA="$head" \
    NATIVE_BINDING_PATHS="$workflow_native_binding_paths" LINUX_ARM_PATHS="$workflow_linux_arm_paths" \
    LINUX_ARCHES_OUTPUT="$file" "$CHOOSE" 2>"$reason")" || status=$?
  if [[ "$expected" == error ]]; then
    if [[ "$status" == 2 && -z "$output" && ! -s "$file" ]] &&
       grep -qF 'HEAD_SHA is empty for a pull request' "$reason"; then
      echo "ok   $description: refused before matrix publication"
      return
    fi
  elif [[ "$status" == 0 && "$(cat "$file")" == "linux_arches=$expected" ]] &&
       grep -qE '^Linux aarch64: (run|skip) \(.+\)$' "$reason"; then
    echo "ok   $description: $expected"
    return
  fi
  echo "FAIL $description: exit $status, expected $expected, got $(cat "$file")"
  failure_count=$((failure_count + 1))
}

both='["x86_64","aarch64"]'
portable='["x86_64"]'
expect_architectures "$portable" "empty diff" pull_request "$base_sha"
expect_architectures "$portable" "documentation only" pull_request "$docs_head_sha"
expect_architectures "$portable" "portable implementation" pull_request "$(pull_request plain change src/string.cr)"
expect_architectures "$both" "one native path" pull_request "$(pull_request native change src/lib_c.cr)"
expect_architectures "$both" "only Linux builds this ARM file" pull_request \
  "$(pull_request linux-arm change src/syscall/aarch64-linux.cr)"
expect_architectures "$both" "deleted ARM code" pull_request \
  "$(pull_request arm-deleted git rm -q src/syscall/aarch64-linux.cr)"
expect_architectures "$both" "new ARM branch in a spec" pull_request \
  "$(pull_request arm-spec put_file spec/std/native_spec.cr '{%% if flag?(:aarch64) %%}\n{%% end %%}\n')"
expect_architectures "$both" "new architecture guard in source" pull_request \
  "$(pull_request arm-source put_file src/cpu.cr 'if target.aarch64?\n  host\nend\n')"
expect_architectures "$both" "Linux changed to Mac on the same path" pull_request \
  "$(pull_request different-platform put_file src/syscall/aarch64-linux.cr 'asm("svc #0")\n')"
expect_architectures "$both" "a Linux-only source file" pull_request \
  "$(pull_request linux-only put_file src/target.cr '{%% skip_file unless flag?(:linux) %%}\n')"
expect_architectures "$portable" "an architecture in a comment" pull_request \
  "$(pull_request arm-doc put_file src/comment.cr '# flag?(:aarch64)\n')"
expect_architectures "$both" "moved out of the native list" pull_request \
  "$(pull_request native-out git mv src/lib_c/aarch64-darwin/c/stdlib.cr tools/moved.cr)"
expect_architectures "$both" "moved into the native list" pull_request \
  "$(pull_request native-in git mv tools/helper.cr src/lib_c/helper.cr)"
expect_architectures "$both" "integration branch push" push ""
GITHUB_REF=refs/tags/v1.22.3-incremental-12 expect_architectures "$both" "release tag" push ""
expect_architectures "$both" "manual" workflow_dispatch ""
expect_architectures "$both" "missing event" "" ""
expect_architectures error "missing head" pull_request ""
for bad in "" 'src/**/wrong'; do
  status=0
  : >"$fixture_directory/arches"
  EVENT_NAME=pull_request BASE_SHA="$base_sha" HEAD_SHA="$docs_head_sha" \
    NATIVE_BINDING_PATHS="$workflow_native_binding_paths" LINUX_ARM_PATHS="$bad" \
    LINUX_ARCHES_OUTPUT="$fixture_directory/arches" "$CHOOSE" >"$fixture_directory/stdout" 2>"$fixture_directory/stderr" || status=$?
  case_count=$((case_count + 1))
  if [[ "$status" != 2 || -s "$fixture_directory/arches" || -s "$fixture_directory/stdout" ]] ||
     ! grep -qF 'LINUX_ARM_PATHS' "$fixture_directory/stderr"; then
    echo "FAIL invalid Linux ARM path list: $bad"
    failure_count=$((failure_count + 1))
  fi
done

# A path can be ARM-sensitive without mentioning a CPU. Keep testing the Mac
# decision too: the Linux safety net must leave the old Mac contract intact.
expect_linux_only() {
  local head
  head="$(pull_request "arm-neighbor-$case_count" "$@")"
  expect_decision skip "Mac decision stays separate for $2" pull_request "$base_sha" "$head"
  expect_architectures "$both" "ARM-sensitive $2" pull_request "$head"
}
for path in \
  src/atomic.cr src/primitives.cr src/compiler/crystal/codegen/call.cr \
  src/compiler/crystal/codegen/line_patch_dwarf.cr src/mutex.cr src/crystal/rw_lock.cr \
  src/sync/mu.cr src/channel.cr src/channel/select.cr src/fiber/stack_pool.cr \
  src/fiber/execution_context/scheduler.cr src/crystal/scheduler.cr \
  src/crystal/mica/regex/lazy_dfa.cr src/crystal/big_num/integer.cr src/float32x4.cr src/int32x4.cr \
  src/crystal/mica/encoding.cr src/crystal/mica/encoding/tables.cr src/crystal/mica/encoding/encoder.cr \
  src/crystal/mica/encoding/decoders/legacy.cr spec/std/regex_spec.cr \
  spec/std/regex/mica_engine_spec.cr spec/support/thread.cr \
  spec/std/atomic_spec.cr spec/std/thread/race_spec.cr spec/std/fiber/execution_context/pool_spec.cr \
  spec/compiler/codegen/c_union_spec.cr spec/compiler-cli/fixtures/foreign_exception.cpp \
  spec/compiler/data/loader/foo.c samples/Makefile samples/mt_gc_test.cr; do
  expect_linux_only change "$path"
done
expect_linux_only put_file src/newcpu.cr '{%% skip_file if flag?(:darwin) %%}\nlib LibC\nend\nasm("dmb ish")\n'
expect_linux_only put_file spec/std/not_apple_spec.cr '{%% skip_file if flag?(:apple) %%}\n'
expect_linux_only put_file src/new_lock.cr 'state = Atomic(Int32).new(0)\n'
expect_linux_only put_file src/new_order.cr 'state.get(:acquire)\n'
expect_linux_only put_file src/new_simd.cr 'v = Int32x4.new(0)\n'
expect_linux_only put_file src/new_arch.cr 'case target.architecture\nwhen "aarch64"\nend\n'
expect_linux_only put_file samples/arch.cr 'case host\nwhen /aarch64|arm64/\nend\n'
expect_linux_only put_file lib/demo/asm.cr '{%% if flag?(:arm64) %%}\n{%% end %%}\n'
expect_linux_only put_file samples/ffi.cr 'lib LibDemo\nend\n'
expect_linux_only put_file samples/later.cr 'require "math"\n\nlib LibDemo\nend\n'
expect_linux_only put_file lib/demo/later.cr 'require "math"\n  private lib LibDemo\n  end\n'
expect_linux_only put_file samples/entry.cr 'require "math"\nfun entry : Nil\nend\n'
expect_linux_only put_file lib/demo/entry.cr 'require "math"\n  fun entry : Nil\n  end\n'
expect_architectures "$portable" "commented library declaration" pull_request \
  "$(pull_request commented-lib put_file samples/dry.cr 'require "math"\n  # lib LibDemo\n')"
expect_architectures "$portable" "neighbor of the encoding directory" pull_request \
  "$(pull_request neighbor-encoding change src/crystal/mica/plain.cr)"
expect_architectures "$portable" "plain library file" pull_request \
  "$(pull_request simple-library put_file lib/demo/plain.cr 'X = 1\n')"
expect_architectures "$portable" "unrelated sample" pull_request "$(pull_request simple-sample change samples/fibonacci.cr)"
expect_architectures "$portable" "lock words in comments" pull_request \
  "$(pull_request comment-only put_file src/plain.cr '# Atomic :release Float32x4 "arm64"\n')"

status=0
EVENT_NAME=push LINUX_ARCHES_OUTPUT="$fixture_directory" "$CHOOSE" >"$fixture_directory/stdout" \
  2>"$fixture_directory/stderr" || status=$?
case_count=$((case_count + 1))
if [[ "$status" != 2 || -s "$fixture_directory/stdout" ]] ||
   ! grep -qF 'cannot write the Linux architecture selection' "$fixture_directory/stderr"; then
  echo "FAIL unreadable Linux output destination"
  failure_count=$((failure_count + 1))
fi

# A decision that cannot be made fails instead of skipping.
expect_decision error "a pull request without a base commit" pull_request "" "${docs_head_sha}"
expect_decision error "a pull request without a head commit" pull_request "${base_sha}" ""
expect_decision error "a head commit the history lacks" pull_request "${base_sha}" 0123456789abcdef0123456789abcdef01234567
expect_decision error "an empty path list" pull_request "${base_sha}" "${docs_head_sha}" ""
expect_decision error "a pattern with a '**' inside it" pull_request "${base_sha}" "${docs_head_sha}" "src/**/x.cr"
expect_decision error "a pattern with a character the script does not read" pull_request "${base_sha}" "${docs_head_sha}" "src/[a]*.cr"

# A changed file whose blob git cannot read (deleted from the object store)
# refuses instead of reading as an absent file.
unreadable_head_sha="$(pull_request unreadable put_file src/unreadable.cr "X = $RANDOM\\n")"
unreadable_blob="$(fixture_git rev-parse "${unreadable_head_sha}:src/unreadable.cr")"
rm -f "${repository}/.git/objects/${unreadable_blob:0:2}/${unreadable_blob:2}"
expect_decision error "a changed file whose contents git cannot read" \
  pull_request "${base_sha}" "${unreadable_head_sha}"

echo "${case_count} cases, ${failure_count} failed"
if [[ "${failure_count}" != 0 ]]; then
  exit 1
fi
