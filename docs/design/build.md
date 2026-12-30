# Build

This document specifies what `golang-build` does with its inputs: the code it generates, the
commands it runs, and how it reports its status. The logic is `scripts/golang-build.sh`, one phase
per bash step of `action.yml`.

Each normative statement carries a `<!-- claim: id -->` anchor, proven by the proofs in
`proofs/build.prova.lua`. The proofs run the script with a `PATH` that holds fake `go`, `gofmt`,
`protoc`, `protoc-gen-go`, `protoc-gen-go-grpc`, `golangci-lint` and `sudo`, each of which can be
left out, plus the system utilities the script needs. The fakes record every command, so nothing is
built, installed or downloaded.

One step is delegated and not proven here: `actions/upload-artifact` uploads the coverage reports.
Whether a real `go` builds your module is your module's business; these proofs pin down the
commands the action asks for.

## The steps

<!-- claim: steps-wired -->
`action.yml` runs these steps in this order, each only under its condition: generate gRPC bindings
and generate the GraphQL server when `run-codegen` is `true`, with tidy when `run-tidy` is `true`
between them; the format check when `run-format-check` is `true`; vet when `run-vet` is `true`;
install golangci-lint and lint when `run-lint` is `true`; build when `run-build` is `true`; test
when `run-test` is `true`; the coverage upload when `archive-coverage` and `run-test` are both
`true`; and the build status always. Every step runs in `working-directory` except installing
golangci-lint, the coverage upload, which uploads `WORKING_DIRECTORY/COVERAGE_PATH` as
`test-coverage-report`, and the build status. Each bash step hands the script only its own inputs,
through `INPUT_*` environment variables, and interpolates none into its `run` line.

protoc runs before tidy because it is a standalone binary that needs nothing resolved, and tidy has
to see `gen/` to resolve what the service imports from it. gqlgen runs after tidy because it runs
through `go run`, so its own dependency has to be resolvable first.

<!-- claim: defaults -->
Without inputs, code generation, tidy, build and test are on, and the format check, vet, lint and
the coverage upload are off. The commands are `gofmt -l .`, `go vet ./...`, `golangci-lint run`,
`go build ./...` and `go test ./...`. The pinned versions are `v1.36.5` for `protoc-gen-go`,
`v1.5.1` for `protoc-gen-go-grpc`, and `v1.62.2` for `golangci-lint`. `coverage-path` is
`coverage` and `working-directory` is `.`.

## Inputs

<!-- claim: inputs-are-data -->
The version inputs (`protoc-gen-go-version`, `protoc-gen-go-grpc-version` and
`golangci-lint-version`) reach the script as environment variables and are passed to `go install`
unchanged. A version that contains `$(...)` is never run as shell code.

Before this rule, the versions were interpolated into the step's bash, so a version containing
`$(...)` ran a command on the runner. Every version string behaves as before.

<!-- claim: commands-are-shell-text -->
The command inputs (`format-command`, and `vet-`, `lint-`, `build-` and `test-command` with their
`-args`) are shell text, as they were when the steps interpolated them: `COMMAND ARGS` is expanded
like a double-quoted string, so `$VAR` and `$(...)` in it expand, then split on whitespace and run.
Quotes inside the text are not shell quoting and stay in the arguments.

## gRPC codegen

<!-- claim: protoc-guarded -->
When `working-directory` has no `proto/` directory, gRPC codegen prints
`No proto/ directory — skipping gRPC codegen` and runs nothing.

<!-- claim: protoc-installs-missing -->
When `proto/` exists, the action first installs whatever of the toolchain isn't on `PATH`: `protoc`
through `sudo apt-get update && sudo apt-get install -y protobuf-compiler`, and each plugin through
`go install google.golang.org/protobuf/cmd/protoc-gen-go@PROTOC_GEN_GO_VERSION` and
`go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@PROTOC_GEN_GO_GRPC_VERSION`. What is
already on `PATH` is used as it is.

<!-- claim: protoc-generate -->
It then makes `gen/` and runs `protoc -I proto --go_out=gen --go_opt=paths=source_relative
--go-grpc_out=gen --go-grpc_opt=paths=source_relative` with every `.proto` file under `proto/`, at
any depth.

## Modules and GraphQL

<!-- claim: tidy -->
Tidy runs `go mod tidy`. When it fails, the step fails with
`::error::go mod tidy failed. Please check the logs above for errors.`

<!-- claim: gqlgen -->
When `working-directory` has a `gqlgen.yml`, GraphQL codegen runs
`go run github.com/99designs/gqlgen generate`, then `go mod tidy`. Without one, it prints
`No gqlgen.yml — skipping GraphQL codegen` and runs nothing. A failed generate fails the step before
the tidy.

## Checks

<!-- claim: format-check -->
The format check runs `format-command` and fails the step when it prints anything, with
`::error::Format check failed. Run 'gofmt -w .' to fix these files:` followed by what it printed.
When it prints nothing, the check passes with `All files are formatted.` A format command that
exits non-zero also fails the step.

<!-- claim: checks -->
Vet, lint, build and test each run `COMMAND ARGS` from their inputs and print it as
`Running command: COMMAND ARGS`. A command that fails fails the step with its error:
`go vet failed.`, `Linting failed.`, `Build failed.` or `Tests failed.`, each followed by
`Please check the logs above for errors.` Before linting, the action runs
`go install github.com/golangci/golangci-lint/cmd/golangci-lint@GOLANGCI_LINT_VERSION`.

## Build status

<!-- claim: build-status -->
The `build-status` output is `success` when the job's status is `success` at the end of the action,
and `failure` otherwise.
