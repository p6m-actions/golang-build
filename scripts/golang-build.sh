#!/usr/bin/env bash
# The logic of p6m-actions/golang-build, one phase per invocation:
#
#   golang-build.sh protoc | tidy | gqlgen | format | vet | lint-install | lint | build | test | status
#
# action.yml runs each phase as its own step. Inputs arrive as INPUT_* environment variables:
#
#   INPUT_PROTOC_GEN_GO_VERSION       protoc-gen-go version to install when missing (default "v1.36.5")
#   INPUT_PROTOC_GEN_GO_GRPC_VERSION  protoc-gen-go-grpc version to install when missing (default "v1.5.1")
#   INPUT_GOLANGCI_LINT_VERSION       golangci-lint version to install (default "v1.62.2")
#   INPUT_FORMAT_COMMAND              (default "gofmt -l .")
#   INPUT_VET_COMMAND, INPUT_VET_ARGS          (default "go vet", "./...")
#   INPUT_LINT_COMMAND, INPUT_LINT_ARGS        (default "golangci-lint run", "")
#   INPUT_BUILD_COMMAND, INPUT_BUILD_ARGS      (default "go build", "./...")
#   INPUT_TEST_COMMAND, INPUT_TEST_ARGS        (default "go test", "./...")
#   JOB_STATUS                        the job's status, for the status phase
#
# The version inputs are data: passed to `go install` as they are. The command inputs are shell
# text, as they always were: expanded like a double-quoted string (so `$VAR` and `$(...)` in them
# expand), then split into words and run. See command_line below.
#
# Outputs go to $GITHUB_OUTPUT. The specification is docs/design/build.md.
set -euo pipefail

output="${GITHUB_OUTPUT:-/dev/null}"
phase="${1:-}"

# The command line for one check: COMMAND and ARGS, joined by a space and expanded as the step's
# bash expanded `CMD="${{ inputs.X-command }} ${{ inputs.X-args }}"` before they moved here.
# The step ran without `set -u`, so an unset variable in a command expands to nothing, as before.
command_line() {
  set +u
  eval "CMD=\"$*\""
  set -u
}

case "$phase" in
  protoc)
    if [ ! -d proto ]; then
      echo "No proto/ directory — skipping gRPC codegen"
      exit 0
    fi
    echo "::group::Generating gRPC bindings"
    # Self-sufficient: golang-setup installs these when it sees proto/, but this action must
    # also work on its own, so install whatever is missing rather than assuming a sibling ran.
    if ! command -v protoc >/dev/null 2>&1; then
      sudo apt-get update && sudo apt-get install -y protobuf-compiler
    fi
    if ! command -v protoc-gen-go >/dev/null 2>&1; then
      go install "google.golang.org/protobuf/cmd/protoc-gen-go@${INPUT_PROTOC_GEN_GO_VERSION-v1.36.5}"
    fi
    if ! command -v protoc-gen-go-grpc >/dev/null 2>&1; then
      go install "google.golang.org/grpc/cmd/protoc-gen-go-grpc@${INPUT_PROTOC_GEN_GO_GRPC_VERSION-v1.5.1}"
    fi
    mkdir -p gen
    # shellcheck disable=SC2046 # one argument per .proto file, as before
    protoc -I proto \
      --go_out=gen --go_opt=paths=source_relative \
      --go-grpc_out=gen --go-grpc_opt=paths=source_relative \
      $(find proto -name '*.proto')
    echo "::endgroup::"
    ;;

  tidy)
    echo "::group::go mod tidy"
    go mod tidy || {
      echo "::error::go mod tidy failed. Please check the logs above for errors."
      exit 1
    }
    echo "::endgroup::"
    ;;

  gqlgen)
    if [ ! -f gqlgen.yml ]; then
      echo "No gqlgen.yml — skipping GraphQL codegen"
      exit 0
    fi
    echo "::group::Generating GraphQL server"
    go run github.com/99designs/gqlgen generate
    go mod tidy
    echo "::endgroup::"
    ;;

  format)
    echo "::group::Running Format Check"
    command_line "${INPUT_FORMAT_COMMAND-gofmt -l .}"
    echo "Running command: $CMD"
    # gofmt reports misformatted files on stdout and still exits 0, so the OUTPUT is the verdict.
    UNFORMATTED="$($CMD)"
    if [ -n "$UNFORMATTED" ]; then
      echo "::error::Format check failed. Run 'gofmt -w .' to fix these files:"
      echo "$UNFORMATTED"
      exit 1
    fi
    echo "All files are formatted."
    echo "::endgroup::"
    ;;

  vet)
    echo "::group::Running Vet"
    command_line "${INPUT_VET_COMMAND-go vet} ${INPUT_VET_ARGS-./...}"
    echo "Running command: $CMD"
    $CMD || {
      echo "::error::go vet failed. Please check the logs above for errors."
      exit 1
    }
    echo "::endgroup::"
    ;;

  lint-install)
    echo "::group::Installing golangci-lint"
    go install "github.com/golangci/golangci-lint/cmd/golangci-lint@${INPUT_GOLANGCI_LINT_VERSION-v1.62.2}"
    echo "::endgroup::"
    ;;

  lint)
    echo "::group::Running Lint"
    command_line "${INPUT_LINT_COMMAND-golangci-lint run} ${INPUT_LINT_ARGS-}"
    echo "Running command: $CMD"
    $CMD || {
      echo "::error::Linting failed. Please check the logs above for errors."
      exit 1
    }
    echo "::endgroup::"
    ;;

  build)
    echo "::group::Running Build"
    command_line "${INPUT_BUILD_COMMAND-go build} ${INPUT_BUILD_ARGS-./...}"
    echo "Running command: $CMD"
    $CMD || {
      echo "::error::Build failed. Please check the logs above for errors."
      exit 1
    }
    echo "::endgroup::"
    ;;

  test)
    echo "::group::Running Tests"
    command_line "${INPUT_TEST_COMMAND-go test} ${INPUT_TEST_ARGS-./...}"
    echo "Running command: $CMD"
    $CMD || {
      echo "::error::Tests failed. Please check the logs above for errors."
      exit 1
    }
    echo "::endgroup::"
    ;;

  status)
    if [ "${JOB_STATUS:-}" == "success" ]; then
      echo "status=success" >> "$output"
    else
      echo "status=failure" >> "$output"
    fi
    ;;

  *)
    echo "usage: golang-build.sh protoc|tidy|gqlgen|format|vet|lint-install|lint|build|test|status" >&2
    exit 2
    ;;
esac
