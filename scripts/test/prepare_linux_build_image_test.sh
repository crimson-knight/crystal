#!/usr/bin/env bash
#
# Integration and boundary tests for scripts/prepare_linux_build_image.sh.
#
# Uses a stub `docker` binary on PATH to verify that:
#   - on `self-hosted`, an unset or empty FORK_CI_IN_BUILD_IMAGE (or any image
#     or workspace mismatch) is refused with the exact diagnostic, `docker` is
#     never invoked, and `$RUNNER_TEMP/in-image` is not created
#   - on `self-hosted` with matching image and physical workspace (direct or via
#     symlink), `$RUNNER_TEMP/in-image` is created as the direct `/mnt` wrapper
#     and `docker` is never invoked
#   - on `github-hosted`, `docker pull "$BUILD_IMAGE"` is invoked and
#     `$RUNNER_TEMP/in-image` is created as the `docker run` wrapper
#   - an unset, empty, or invalid RUNNER_ENVIRONMENT or missing RUNNER_TEMP is
#     refused without invoking `docker`
#
# Run it from anywhere: scripts/test/prepare_linux_build_image_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly PREPARE="${REPO_ROOT}/scripts/prepare_linux_build_image.sh"

readonly image="crystallang/crystal:1.20.0-build@sha256:8e53b027cd2e9d18051500399ad12ca80d99e5c4230de6a3b32cb9fe944afe61"

tmp_root="$(mktemp -d)"
trap 'rm -rf "${tmp_root}"' EXIT

phys_root="$(cd "${tmp_root}" && pwd -P)"
mkdir -p "${phys_root}/bin" "${phys_root}/mnt" "${phys_root}/other"
ln -s "${phys_root}/mnt" "${phys_root}/work-link"

readonly expected_ws="${phys_root}/mnt"
readonly docker_log="${phys_root}/docker.log"

cat > "${phys_root}/bin/docker" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "\$*" >> "${docker_log}"
if [[ "\${1:-}" == "run" ]]; then
  shift
  env_args=()
  while [[ \$# -gt 0 ]]; do
    case "\$1" in
      -e)
        spec="\$2"
        shift 2
        if [[ "\${spec}" == *=* ]]; then
          env_args+=("\${spec}")
        elif [[ -n "\${!spec+set}" ]]; then
          env_args+=("\${spec}=\${!spec}")
        fi
        ;;
      -u|-v|-w|--security-opt)
        shift 2
        ;;
      --rm|--init|-t)
        shift
        ;;
      *)
        # Image name followed by /bin/sh -c <cmd>
        shift
        if [[ "\${1:-}" == "/bin/sh" && "\${2:-}" == "-c" ]]; then
          exec env -i PATH="\${PATH}" "\${env_args[@]}" /bin/sh -c "\$3"
        fi
        exit 2
        ;;
    esac
  done
  exit 2
fi
exit 0
EOF
chmod +x "${phys_root}/bin/docker"

readonly test_path="${phys_root}/bin:${PATH}"

failure_count=0
case_count=0

reset_case_dir() {
  rm -f "${docker_log}"
  rm -rf "${phys_root}/runner-temp"
  mkdir -p "${phys_root}/runner-temp"
}

# expect_self_hosted_accepted DESCRIPTION WORKSPACE
expect_self_hosted_accepted() {
  local description="$1" workspace="$2"
  local output status=0
  case_count=$((case_count + 1))
  reset_case_dir
  output="$(PATH="${test_path}" RUNNER_ENVIRONMENT="self-hosted" RUNNER_TEMP="${phys_root}/runner-temp" \
    FORK_CI_IN_BUILD_IMAGE="${image}" GITHUB_WORKSPACE="${workspace}" \
    "${PREPARE}" "${image}" "${expected_ws}" 2>&1)" || status=$?
  if [[ "${status}" != 0 ]]; then
    echo "FAIL ${description}: exit ${status}, output: ${output}"
    failure_count=$((failure_count + 1))
  elif [[ -e "${docker_log}" ]]; then
    echo "FAIL ${description}: docker was invoked ($(cat "${docker_log}"))"
    failure_count=$((failure_count + 1))
  elif [[ ! -x "${phys_root}/runner-temp/in-image" ]]; then
    echo "FAIL ${description}: in-image wrapper not created or not executable"
    failure_count=$((failure_count + 1))
  elif grep -q "docker run" "${phys_root}/runner-temp/in-image"; then
    echo "FAIL ${description}: self-hosted wrapper unexpectedly invokes docker"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description}: exit 0, direct wrapper, docker not invoked"
  fi
}

# expect_refused_no_docker DESCRIPTION EXPECTED_DIAGNOSTIC CMD...
expect_refused_no_docker() {
  local description="$1" expected_diag="$2"
  shift 2
  local output status=0
  case_count=$((case_count + 1))
  reset_case_dir
  output="$("$@" 2>&1)" || status=$?
  if [[ "${status}" != 1 ]]; then
    echo "FAIL ${description}: exit ${status}, expected 1 (output: ${output})"
    failure_count=$((failure_count + 1))
  elif [[ "${output}" != "${expected_diag}" ]]; then
    echo "FAIL ${description}: diagnostic '${output}', expected '${expected_diag}'"
    failure_count=$((failure_count + 1))
  elif [[ -e "${docker_log}" ]]; then
    echo "FAIL ${description}: docker was invoked ($(cat "${docker_log}"))"
    failure_count=$((failure_count + 1))
  elif [[ -e "${phys_root}/runner-temp/in-image" ]]; then
    echo "FAIL ${description}: in-image wrapper was created despite refusal"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description}: exit 1, docker not invoked (${output})"
  fi
}

# --- Self-hosted (Studio) path ---

expect_self_hosted_accepted "self-hosted: exact image and physical workspace" "${expected_ws}"
expect_self_hosted_accepted "self-hosted: exact image and symlink to physical workspace" "${phys_root}/work-link"

expect_refused_no_docker \
  "self-hosted: FORK_CI_IN_BUILD_IMAGE unset must not fall back to docker" \
  "::error::FORK_CI_IN_BUILD_IMAGE is not set" \
  env -u FORK_CI_IN_BUILD_IMAGE PATH="${test_path}" RUNNER_ENVIRONMENT="self-hosted" \
    RUNNER_TEMP="${phys_root}/runner-temp" GITHUB_WORKSPACE="${expected_ws}" \
    "${PREPARE}" "${image}" "${expected_ws}"

expect_refused_no_docker \
  "self-hosted: FORK_CI_IN_BUILD_IMAGE empty must not fall back to docker" \
  "::error::FORK_CI_IN_BUILD_IMAGE is not set" \
  env PATH="${test_path}" RUNNER_ENVIRONMENT="self-hosted" \
    RUNNER_TEMP="${phys_root}/runner-temp" FORK_CI_IN_BUILD_IMAGE="" GITHUB_WORKSPACE="${expected_ws}" \
    "${PREPARE}" "${image}" "${expected_ws}"

wrong_image="${image%1}2"
expect_refused_no_docker \
  "self-hosted: mismatched image refused without invoking docker" \
  "::error::this runner's VM is made from ${wrong_image}, and this workflow wants ${image}" \
  env PATH="${test_path}" RUNNER_ENVIRONMENT="self-hosted" \
    RUNNER_TEMP="${phys_root}/runner-temp" FORK_CI_IN_BUILD_IMAGE="${wrong_image}" GITHUB_WORKSPACE="${expected_ws}" \
    "${PREPARE}" "${image}" "${expected_ws}"

expect_refused_no_docker \
  "self-hosted: mismatched physical workspace refused without invoking docker" \
  "::error::the checkout (${phys_root}/other) is not ${expected_ws} on this runner" \
  env PATH="${test_path}" RUNNER_ENVIRONMENT="self-hosted" \
    RUNNER_TEMP="${phys_root}/runner-temp" FORK_CI_IN_BUILD_IMAGE="${image}" GITHUB_WORKSPACE="${phys_root}/other" \
    "${PREPARE}" "${image}" "${expected_ws}"

# --- GitHub-hosted path ---

case_count=$((case_count + 1))
reset_case_dir
output=""
status=0
output="$(env -u FORK_CI_IN_BUILD_IMAGE PATH="${test_path}" RUNNER_ENVIRONMENT="github-hosted" \
  RUNNER_TEMP="${phys_root}/runner-temp" GITHUB_WORKSPACE="${phys_root}/other" \
  "${PREPARE}" "${image}" "${expected_ws}" 2>&1)" || status=$?
if [[ "${status}" != 0 ]]; then
  echo "FAIL github-hosted: valid image: exit ${status}, output: ${output}"
  failure_count=$((failure_count + 1))
elif [[ ! -e "${docker_log}" || "$(cat "${docker_log}")" != "pull ${image}" ]]; then
  echo "FAIL github-hosted: expected 'pull ${image}', got '$(cat "${docker_log}" 2>/dev/null || true)'"
  failure_count=$((failure_count + 1))
elif [[ ! -x "${phys_root}/runner-temp/in-image" ]] || ! grep -q "exec docker run" "${phys_root}/runner-temp/in-image"; then
  echo "FAIL github-hosted: docker wrapper not created"
  failure_count=$((failure_count + 1))
else
  echo "ok   github-hosted: pulls image and writes docker wrapper"
fi

expect_refused_no_docker \
  "github-hosted: empty BUILD_IMAGE refused without invoking docker" \
  "::error::expected build image is not set" \
  env -u FORK_CI_IN_BUILD_IMAGE PATH="${test_path}" RUNNER_ENVIRONMENT="github-hosted" \
    RUNNER_TEMP="${phys_root}/runner-temp" GITHUB_WORKSPACE="${phys_root}/other" \
    "${PREPARE}" "" "${expected_ws}"

# --- Invalid or missing RUNNER_ENVIRONMENT / RUNNER_TEMP ---

expect_refused_no_docker \
  "runner-environment: unset refused without invoking docker" \
  "::error::RUNNER_ENVIRONMENT must be self-hosted or github-hosted, not ''" \
  env -u RUNNER_ENVIRONMENT PATH="${test_path}" \
    RUNNER_TEMP="${phys_root}/runner-temp" FORK_CI_IN_BUILD_IMAGE="${image}" GITHUB_WORKSPACE="${expected_ws}" \
    "${PREPARE}" "${image}" "${expected_ws}"

for bad_env in "" "self-hosted " "Self-Hosted" "studio"; do
  expect_refused_no_docker \
    "runner-environment: '${bad_env}' refused without invoking docker" \
    "::error::RUNNER_ENVIRONMENT must be self-hosted or github-hosted, not '${bad_env}'" \
    env PATH="${test_path}" RUNNER_ENVIRONMENT="${bad_env}" \
      RUNNER_TEMP="${phys_root}/runner-temp" FORK_CI_IN_BUILD_IMAGE="${image}" GITHUB_WORKSPACE="${expected_ws}" \
      "${PREPARE}" "${image}" "${expected_ws}"
done

expect_refused_no_docker \
  "runner-temp: unset refused without invoking docker" \
  "::error::RUNNER_TEMP is not set" \
  env -u RUNNER_TEMP PATH="${test_path}" RUNNER_ENVIRONMENT="self-hosted" \
    FORK_CI_IN_BUILD_IMAGE="${image}" GITHUB_WORKSPACE="${expected_ws}" \
    "${PREPARE}" "${image}" "${expected_ws}"

expect_refused_no_docker \
  "runner-temp: empty refused without invoking docker" \
  "::error::RUNNER_TEMP is not set" \
  env PATH="${test_path}" RUNNER_ENVIRONMENT="self-hosted" RUNNER_TEMP="" \
    FORK_CI_IN_BUILD_IMAGE="${image}" GITHUB_WORKSPACE="${expected_ws}" \
    "${PREPARE}" "${image}" "${expected_ws}"

# --- Wrapper environment equivalence (self-hosted vs github-hosted) ---

filter_shell_internals() {
  grep -v -E '^(PWD|SHLVL|_)=' | sort
}

# expect_env_equivalence DESCRIPTION SPEC_SPLIT_DOTS_MODE (set|unset)
expect_env_equivalence() {
  local description="$1" dots_mode="$2"
  local studio_dir="${phys_root}/eq-studio"
  local docker_dir="${phys_root}/eq-docker"
  local studio_env docker_env
  local -a dots_args=()
  case_count=$((case_count + 1))

  rm -rf "${studio_dir}" "${docker_dir}" "${docker_log}"
  mkdir -p "${studio_dir}" "${docker_dir}"

  PATH="${test_path}" RUNNER_ENVIRONMENT="self-hosted" RUNNER_TEMP="${studio_dir}" \
    FORK_CI_IN_BUILD_IMAGE="${image}" GITHUB_WORKSPACE="${expected_ws}" \
    "${PREPARE}" "${image}" "${expected_ws}" >/dev/null
  env -u FORK_CI_IN_BUILD_IMAGE PATH="${test_path}" RUNNER_ENVIRONMENT="github-hosted" \
    RUNNER_TEMP="${docker_dir}" GITHUB_WORKSPACE="${expected_ws}" \
    "${PREPARE}" "${image}" "${expected_ws}" >/dev/null

  if [[ "${dots_mode}" == "set" ]]; then
    dots_args=(SPEC_SPLIT_DOTS=160)
  else
    dots_args=(-u SPEC_SPLIT_DOTS)
  fi

  studio_env="$(env "${dots_args[@]}" \
    PATH="${test_path}" \
    GITHUB_WORKSPACE="${expected_ws}" \
    RUNNER_ENVIRONMENT="self-hosted" \
    FORK_CI_IN_BUILD_IMAGE="${image}" \
    ACTIONS_RUNTIME_TOKEN="secret-token" \
    LEAKED_VAR="should-not-leak" \
    "${studio_dir}/in-image" 'env' | filter_shell_internals)"

  docker_env="$(env "${dots_args[@]}" \
    PATH="${test_path}" \
    BUILD_IMAGE="${image}" \
    GITHUB_WORKSPACE="${expected_ws}" \
    RUNNER_ENVIRONMENT="github-hosted" \
    ACTIONS_RUNTIME_TOKEN="secret-token" \
    LEAKED_VAR="should-not-leak" \
    "${docker_dir}/in-image" 'env' | filter_shell_internals)"

  if [[ "${studio_env}" != "${docker_env}" ]]; then
    echo "FAIL ${description}: environments differ"
    echo "  studio: ${studio_env}"
    echo "  docker: ${docker_env}"
    failure_count=$((failure_count + 1))
  elif printf '%s\n' "${studio_env}" | grep -q -E '^(GITHUB_WORKSPACE|RUNNER_ENVIRONMENT|FORK_CI_IN_BUILD_IMAGE|ACTIONS_RUNTIME_TOKEN|LEAKED_VAR)='; then
    echo "FAIL ${description}: runner variables leaked into wrapper environment"
    failure_count=$((failure_count + 1))
  elif [[ "${dots_mode}" == "set" ]] && ! printf '%s\n' "${studio_env}" | grep -qx 'SPEC_SPLIT_DOTS=160'; then
    echo "FAIL ${description}: SPEC_SPLIT_DOTS=160 missing when set"
    failure_count=$((failure_count + 1))
  elif [[ "${dots_mode}" == "unset" ]] && printf '%s\n' "${studio_env}" | grep -q '^SPEC_SPLIT_DOTS='; then
    echo "FAIL ${description}: SPEC_SPLIT_DOTS present when unset"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description}: identical clean variable set"
  fi
}

expect_env_equivalence "env equivalence: SPEC_SPLIT_DOTS set and runner vars excluded" set
expect_env_equivalence "env equivalence: SPEC_SPLIT_DOTS unset and runner vars excluded" unset

echo "${case_count} cases, ${failure_count} failed"
if [[ "${failure_count}" != 0 ]]; then
  exit 1
fi
