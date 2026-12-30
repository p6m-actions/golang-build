-- Proofs for scripts/golang-build.sh and the steps in action.yml that run it.
--
-- Each proof runs one phase of the script in a scratch repository whose PATH holds only fake Go
-- tools and the handful of system utilities the script uses, so whether `protoc` is installed is
-- the proof's choice, not the machine's. The fakes record every command they're given, one
-- argument per field, so a proof reads back exactly what the action asked for and in what order.
-- Nothing is built, installed or downloaded.
--
-- BUILD_SCRIPT points the suite at another copy of the script (to see a proof go red against a
-- broken version).

local SCRIPT = os.getenv("BUILD_SCRIPT") or (prova.root .. "/scripts/golang-build.sh")
local D = "docs/design/build.md#"

-- The tools a world can hold. Each is the same fake, installed under the tool's name.
local TOOLS = { "go", "gofmt", "protoc", "protoc-gen-go", "protoc-gen-go-grpc", "golangci-lint", "sudo" }

-- The system utilities the script and the fake use, linked into the world's PATH from the host.
local UTILS = { "bash", "env", "find", "mkdir", "sed", "cat", "basename", "dirname", "rm", "sort", "tr", "cut", "touch", "ls" }

-- The fake. Each call appends one line to $FAKE_LOG: the tool's name, then its arguments, joined
-- by the unit separator (\31), so an argument with spaces stays one field.
--   FAKE_FAIL         "tool arg1" of a command that fails, e.g. "go vet" or "golangci-lint run"
--   FAKE_GOFMT_OUT    what `gofmt` prints (the files it would reformat)
local FAKE = [=[#!/usr/bin/env bash
name="$(basename "$0")"
( IFS=$'\037'; printf '%s\n' "$name${*:+$'\037'}$*" ) >> "$FAKE_LOG"
if [ -n "${FAKE_FAIL:-}" ] && [ "$FAKE_FAIL" = "$name ${1:-}" ]; then
  echo "fake $name: failing as asked" >&2
  exit 1
fi
if [ "$name" = "gofmt" ] && [ -n "${FAKE_GOFMT_OUT:-}" ]; then
  printf '%s\n' "$FAKE_GOFMT_OUT"
fi
exit 0
]=]

local function lines(s)
  local out = {}
  for l in (s or ""):gmatch("[^\n]+") do out[#out + 1] = l end
  return out
end

local function split(s, sep)
  local out = {}
  for field in (s .. sep):gmatch("(.-)" .. sep) do out[#out + 1] = field end
  return out
end

local function joined(list) return table.concat(list, " ") end

local function trim(s) return (s:gsub("%s+$", "")) end

-- A scratch repository with the fakes on PATH. opts.missing: tools the world doesn't have.
local worlds = 0
local function world(t, opts)
  opts = opts or {}
  worlds = worlds + 1
  local root = t:tempdir("world" .. worlds)
  local w = { root = root, repo = root .. "/repo", bin = root .. "/bin", log = root .. "/tools.log" }
  fs.mkdir(w.repo)
  fs.mkdir(w.bin)
  local missing = {}
  for _, m in ipairs(opts.missing or {}) do missing[m] = true end
  for _, tool in ipairs(TOOLS) do
    if not missing[tool] then
      fs.write(w.bin .. "/" .. tool, FAKE)
      shell.run({ "chmod", "+x", w.bin .. "/" .. tool }, { check = true })
    end
  end
  for _, util in ipairs(UTILS) do
    local host = trim(shell.run({ "bash", "-c", "command -v " .. util }, { check = true }).stdout)
    shell.run({ "ln", "-s", host, w.bin .. "/" .. util }, { check = true })
  end
  fs.write(w.log, "")

  -- Run one phase in the repository. env: INPUT_*, JOB_STATUS and FAKE_* overrides.
  function w.run(phase, env)
    local output = root .. "/github_output"
    fs.write(output, "")
    local e = { PATH = w.bin, GITHUB_OUTPUT = output, FAKE_LOG = w.log }
    for k, v in pairs(env or {}) do e[k] = v end
    local r = shell.run({ w.bin .. "/bash", SCRIPT, phase }, { cwd = w.repo, env = e, merge_stderr = true, timeout = "30s" })
    local out = {}
    for _, l in ipairs(lines(fs.read(output))) do
      local k, v = l:match("^([%w_%-]+)=(.*)$")
      if k then out[k] = v end
    end
    return { code = r.code, log = r.stdout, out = out, raw = fs.read(output) }
  end

  -- Every tool command so far, each joined with spaces ("go mod tidy").
  function w.calls()
    local out = {}
    for _, l in ipairs(lines(fs.read(w.log))) do out[#out + 1] = joined(split(l, "\31")) end
    return out
  end

  -- Every tool command so far, each a list of its arguments (the tool's name first).
  function w.argv()
    local out = {}
    for _, l in ipairs(lines(fs.read(w.log))) do out[#out + 1] = split(l, "\31") end
    return out
  end

  return w
end

local function opts(covers)
  return { requires = { "bash" }, covers = covers }
end

local function action() return fs.read(prova.root .. "/action.yml") end

-- The text of one step, from its `- name:` to the next step or the end of the steps.
local function step(text, name)
  local s = text:find("    - name: " .. name .. "\n", 1, true)
  assert(s, "no step named " .. name)
  local e = text:find("\n    %- name:", s + 1) or text:find("\n# Define the branding", s + 1)
  return text:sub(s, e)
end

-- The default of one input, as action.yml declares it.
local function default(text, input)
  local s = text:find("\n  " .. input:gsub("%-", "%%-") .. ":\n")
  assert(s, "no input " .. input)
  return text:sub(s):match('\n    default: "([^"]*)"')
end

-- ── the steps ────────────────────────────────────────────────────────────────────────────────

local STEPS = {
  -- name, phase (nil: not a script step), condition, runs in working-directory, env it passes
  { "Generate gRPC bindings", "protoc", "inputs.run-codegen == 'true'", true,
    { "INPUT_PROTOC_GEN_GO_VERSION: ${{ inputs.protoc-gen-go-version }}",
      "INPUT_PROTOC_GEN_GO_GRPC_VERSION: ${{ inputs.protoc-gen-go-grpc-version }}" } },
  { "Tidy modules", "tidy", "inputs.run-tidy == 'true'", true, {} },
  { "Generate GraphQL server", "gqlgen", "inputs.run-codegen == 'true'", true, {} },
  { "Format Check", "format", "inputs.run-format-check == 'true'", true,
    { "INPUT_FORMAT_COMMAND: ${{ inputs.format-command }}" } },
  { "Vet", "vet", "inputs.run-vet == 'true'", true,
    { "INPUT_VET_COMMAND: ${{ inputs.vet-command }}", "INPUT_VET_ARGS: ${{ inputs.vet-args }}" } },
  { "Install golangci-lint", "lint-install", "inputs.run-lint == 'true'", false,
    { "INPUT_GOLANGCI_LINT_VERSION: ${{ inputs.golangci-lint-version }}" } },
  { "Lint", "lint", "inputs.run-lint == 'true'", true,
    { "INPUT_LINT_COMMAND: ${{ inputs.lint-command }}", "INPUT_LINT_ARGS: ${{ inputs.lint-args }}" } },
  { "Build", "build", "inputs.run-build == 'true'", true,
    { "INPUT_BUILD_COMMAND: ${{ inputs.build-command }}", "INPUT_BUILD_ARGS: ${{ inputs.build-args }}" } },
  { "Test", "test", "inputs.run-test == 'true'", true,
    { "INPUT_TEST_COMMAND: ${{ inputs.test-command }}", "INPUT_TEST_ARGS: ${{ inputs.test-args }}" } },
  { "Archive code coverage results", nil, "inputs.archive-coverage == 'true' && inputs.run-test == 'true'", false, {} },
  { "Set build status", "status", "always()", false, { "JOB_STATUS: ${{ job.status }}" } },
}

prova.test("action.yml runs each phase, in order, under its condition, in the working directory", opts({ D .. "steps-wired" }), function(t)
  local a = action()
  local names = {}
  for name in a:gmatch("\n    %- name: ([^\n]+)") do names[#names + 1] = name end
  local want = {}
  for _, s in ipairs(STEPS) do want[#want + 1] = s[1] end
  t:expect(table.concat(names, " | ")):equals(table.concat(want, " | "))

  local order = {}
  for phase in a:gmatch('scripts/golang%-build%.sh" ([%a%-]+)') do order[#order + 1] = phase end
  t:expect(joined(order)):equals("protoc tidy gqlgen format vet lint-install lint build test status")

  for run in a:gmatch("run: ([^\n]+)") do
    t:expect(run, "a run line interpolates an expression"):never():contains("${{")
  end

  for _, s in ipairs(STEPS) do
    local name, phase, cond, in_wd, env = s[1], s[2], s[3], s[4], s[5]
    local b = step(a, name)
    t:expect(b, name):contains("      if: " .. cond .. "\n")
    if phase then
      t:expect(b, name):contains('run: bash "${GITHUB_ACTION_PATH}/scripts/golang-build.sh" ' .. phase .. "\n")
    end
    if in_wd then
      t:expect(b, name .. " runs in the working directory"):contains("working-directory: ${{ inputs.working-directory }}")
    else
      t:expect(b, name .. " runs at the workspace root"):never():contains("working-directory:")
    end
    for _, var in ipairs(env) do t:expect(b, name .. " passes " .. var):contains(var) end
    local _, n = b:gsub("\n        [A-Z_]+: ", "")
    t:expect(n, name .. " passes only its own inputs"):equals(#env)
  end

  local upload = step(a, "Archive code coverage results")
  t:expect(upload):contains("uses: actions/upload-artifact@v6")
  t:expect(upload):contains("name: test-coverage-report")
  t:expect(upload):contains("path: ${{ inputs.working-directory }}/${{ inputs.coverage-path }}")
  t:expect(step(a, "Set build status")):contains("id: build-status")
  t:expect(a):contains("value: ${{ steps.build-status.outputs.status }}")
end)

prova.test("the defaults: codegen, tidy, build and test on; format, vet, lint and coverage off", opts({ D .. "defaults" }), function(t)
  local a = action()
  local want = {
    ["run-codegen"] = "true", ["protoc-gen-go-version"] = "v1.36.5", ["protoc-gen-go-grpc-version"] = "v1.5.1",
    ["run-tidy"] = "true",
    ["run-format-check"] = "false", ["format-command"] = "gofmt -l .",
    ["run-vet"] = "false", ["vet-command"] = "go vet", ["vet-args"] = "./...",
    ["run-lint"] = "false", ["lint-command"] = "golangci-lint run", ["lint-args"] = "", ["golangci-lint-version"] = "v1.62.2",
    ["run-build"] = "true", ["build-command"] = "go build", ["build-args"] = "./...",
    ["run-test"] = "true", ["test-command"] = "go test", ["test-args"] = "./...",
    ["archive-coverage"] = "false", ["coverage-path"] = "coverage", ["working-directory"] = ".",
  }
  for input, value in pairs(want) do
    t:expect(default(a, input), input):equals(value)
  end

  -- Run without inputs, the script falls back to the same commands.
  local w = world(t)
  for _, phase in ipairs({ "format", "vet", "lint-install", "lint", "build", "test" }) do
    t:expect(w.run(phase, {}).code, phase):equals(0)
  end
  t:expect(table.concat(w.calls(), "\n")):equals(table.concat({
    "gofmt -l .",
    "go vet ./...",
    "go install github.com/golangci/golangci-lint/cmd/golangci-lint@v1.62.2",
    "golangci-lint run",
    "go build ./...",
    "go test ./...",
  }, "\n"))
end)

-- ── gRPC codegen ─────────────────────────────────────────────────────────────────────────────

prova.test("without proto/, gRPC codegen is skipped and runs nothing", opts({ D .. "protoc-guarded" }), function(t)
  local w = world(t, { missing = { "protoc", "protoc-gen-go", "protoc-gen-go-grpc" } })
  local r = w.run("protoc", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(r.log):contains("No proto/ directory — skipping gRPC codegen")
  t:expect(#w.calls(), "a tool ran"):equals(0)
  t:expect(fs.exists(w.repo .. "/gen"), "gen/ was made"):is_false()
end)

prova.test("protoc generates Go and gRPC bindings for every .proto under proto/ into gen/", opts({ D .. "protoc-generate" }), function(t)
  local w = world(t)
  fs.mkdir(w.repo .. "/proto/api/v1")
  fs.write(w.repo .. "/proto/health.proto", "syntax = \"proto3\";\n")
  fs.write(w.repo .. "/proto/api/v1/orders.proto", "syntax = \"proto3\";\n")
  fs.write(w.repo .. "/proto/README.md", "not a proto\n")
  local r = w.run("protoc", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(fs.exists(w.repo .. "/gen")):is_true()
  local calls = w.argv()
  t:expect(#calls, "only protoc ran: " .. table.concat(w.calls(), "; ")):equals(1)
  local argv = calls[1]
  local head = {}
  for i = 1, 7 do head[i] = argv[i] end
  t:expect(joined(head)):equals("protoc -I proto --go_out=gen --go_opt=paths=source_relative --go-grpc_out=gen --go-grpc_opt=paths=source_relative")
  local files = {}
  for i = 8, #argv do files[#files + 1] = argv[i] end
  table.sort(files)
  t:expect(joined(files)):equals("proto/api/v1/orders.proto proto/health.proto")
  t:expect(r.log):contains("::group::Generating gRPC bindings")
  t:expect(r.log):contains("::endgroup::")
end)

prova.test("whatever of protoc and its plugins is missing is installed first, at the pinned versions", opts({ D .. "protoc-installs-missing" }), function(t)
  local w = world(t, { missing = { "protoc", "protoc-gen-go", "protoc-gen-go-grpc" } })
  fs.mkdir(w.repo .. "/proto")
  fs.write(w.repo .. "/proto/a.proto", "")
  -- protoc is missing too, so generation itself fails once the installs have run.
  w.run("protoc", { INPUT_PROTOC_GEN_GO_VERSION = "v1.30.0", INPUT_PROTOC_GEN_GO_GRPC_VERSION = "v1.3.0" })
  t:expect(table.concat(w.calls(), "\n")):equals(table.concat({
    "sudo apt-get update",
    "sudo apt-get install -y protobuf-compiler",
    "go install google.golang.org/protobuf/cmd/protoc-gen-go@v1.30.0",
    "go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@v1.3.0",
  }, "\n"))

  local p = world(t, { missing = { "protoc-gen-go-grpc" } })
  fs.mkdir(p.repo .. "/proto")
  fs.write(p.repo .. "/proto/a.proto", "")
  t:expect(p.run("protoc", {}).code):equals(0)
  local calls = p.calls()
  t:expect(calls[1], "only the missing plugin is installed"):equals("go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@v1.5.1")
  t:expect(calls[2]):contains("protoc -I proto")
  t:expect(#calls):equals(2)
end)

prova.test("a version input carrying $(...) is passed to go install, never run", opts({ D .. "inputs-are-data" }), function(t)
  local w = world(t, { missing = { "protoc-gen-go" } })
  fs.mkdir(w.repo .. "/proto")
  fs.write(w.repo .. "/proto/a.proto", "")
  local marker = w.root .. "/pwned"
  local version = "v1.0.0$(touch " .. marker .. ")"
  w.run("protoc", { INPUT_PROTOC_GEN_GO_VERSION = version })
  t:expect(fs.exists(marker), "the version ran as shell code"):is_false()
  t:expect(w.calls()[1]):equals("go install google.golang.org/protobuf/cmd/protoc-gen-go@" .. version)

  local l = world(t)
  local lv = "v1.62.2$(touch " .. marker .. ")"
  l.run("lint-install", { INPUT_GOLANGCI_LINT_VERSION = lv })
  t:expect(fs.exists(marker), "the lint version ran as shell code"):is_false()
  t:expect(l.calls()[1]):equals("go install github.com/golangci/golangci-lint/cmd/golangci-lint@" .. lv)
end)

-- ── modules and GraphQL ──────────────────────────────────────────────────────────────────────

prova.test("tidy runs go mod tidy, and a failed tidy fails the step with an error", opts({ D .. "tidy" }), function(t)
  local w = world(t)
  local r = w.run("tidy", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(table.concat(w.calls(), "\n")):equals("go mod tidy")
  t:expect(r.log):contains("::group::go mod tidy")

  local f = world(t)
  local fr = f.run("tidy", { FAKE_FAIL = "go mod" })
  t:expect(fr.code):equals(1)
  t:expect(fr.log):contains("::error::go mod tidy failed. Please check the logs above for errors.")
end)

prova.test("with gqlgen.yml, gqlgen generates the server, then go mod tidy; without, nothing runs", opts({ D .. "gqlgen" }), function(t)
  local none = world(t)
  local nr = none.run("gqlgen", {})
  t:expect(nr.code, nr.log):equals(0)
  t:expect(nr.log):contains("No gqlgen.yml — skipping GraphQL codegen")
  t:expect(#none.calls()):equals(0)

  local w = world(t)
  fs.write(w.repo .. "/gqlgen.yml", "schema: [graph/*.graphqls]\n")
  local r = w.run("gqlgen", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(table.concat(w.calls(), "\n")):equals("go run github.com/99designs/gqlgen generate\ngo mod tidy")

  local f = world(t)
  fs.write(f.repo .. "/gqlgen.yml", "")
  t:expect(f.run("gqlgen", { FAKE_FAIL = "go run" }).code, "a failed generate fails the step"):never():equals(0)
  t:expect(#f.calls(), "tidy ran after a failed generate"):equals(1)
end)

-- ── the checks ───────────────────────────────────────────────────────────────────────────────

prova.test("the format check fails on any output from the format command, listing the files", opts({ D .. "format-check" }), function(t)
  local w = world(t)
  local r = w.run("format", { FAKE_GOFMT_OUT = "main.go\ninternal/x.go" })
  t:expect(r.code):equals(1)
  t:expect(r.log):contains("Running command: gofmt -l .")
  t:expect(r.log):contains("::error::Format check failed. Run 'gofmt -w .' to fix these files:\nmain.go\ninternal/x.go")

  local ok = world(t)
  local okr = ok.run("format", { INPUT_FORMAT_COMMAND = "gofmt -l ./cmd" })
  t:expect(okr.code, okr.log):equals(0)
  t:expect(okr.log):contains("All files are formatted.")
  t:expect(ok.calls()[1]):equals("gofmt -l ./cmd")

  local f = world(t)
  t:expect(f.run("format", { FAKE_FAIL = "gofmt -l" }).code, "a format command that fails fails the step"):never():equals(0)
end)

local CHECKS = {
  -- phase, command input, args input, default command, error
  { "vet", "INPUT_VET_COMMAND", "INPUT_VET_ARGS", "go vet", "::error::go vet failed. Please check the logs above for errors." },
  { "lint", "INPUT_LINT_COMMAND", "INPUT_LINT_ARGS", "golangci-lint run", "::error::Linting failed. Please check the logs above for errors." },
  { "build", "INPUT_BUILD_COMMAND", "INPUT_BUILD_ARGS", "go build", "::error::Build failed. Please check the logs above for errors." },
  { "test", "INPUT_TEST_COMMAND", "INPUT_TEST_ARGS", "go test", "::error::Tests failed. Please check the logs above for errors." },
}

prova.test("vet, lint, build and test run COMMAND ARGS, and a failure fails the step with its error", opts({ D .. "checks" }), function(t)
  for _, c in ipairs(CHECKS) do
    local phase, cmd_var, args_var, cmd, err = c[1], c[2], c[3], c[4], c[5]
    local w = world(t)
    local r = w.run(phase, { [cmd_var] = cmd, [args_var] = "./cmd/... -tags=integration" })
    t:expect(r.code, phase .. ": " .. r.log):equals(0)
    t:expect(table.concat(w.calls(), "\n"), phase):equals(cmd .. " ./cmd/... -tags=integration")
    t:expect(r.log, phase):contains("Running command: " .. cmd .. " ./cmd/... -tags=integration")

    local f = world(t)
    local tool, sub = cmd:match("^(%S+) (%S+)")
    local fr = f.run(phase, { FAKE_FAIL = tool .. " " .. sub })
    t:expect(fr.code, phase .. " fails"):equals(1)
    t:expect(fr.log, phase):contains(err)
  end
end)

prova.test("installing golangci-lint is go install at golangci-lint-version", opts({ D .. "checks" }), function(t)
  local w = world(t)
  local r = w.run("lint-install", { INPUT_GOLANGCI_LINT_VERSION = "v1.60.0" })
  t:expect(r.code, r.log):equals(0)
  t:expect(table.concat(w.calls(), "\n")):equals("go install github.com/golangci/golangci-lint/cmd/golangci-lint@v1.60.0")
  t:expect(world(t).run("lint-install", { FAKE_FAIL = "go install" }).code, "a failed install fails the step"):never():equals(0)
end)

prova.test("command inputs are shell text: expanded, then split into words", opts({ D .. "commands-are-shell-text" }), function(t)
  local w = world(t)
  fs.mkdir(w.repo .. "/coverage")
  local r = w.run("test", {
    INPUT_TEST_COMMAND = "go test",
    INPUT_TEST_ARGS = "$(echo ./pkg/...) -coverprofile=${COVER_DIR}/cover.out -run 'TestA'",
    COVER_DIR = "coverage",
  })
  t:expect(r.code, r.log):equals(0)
  -- Quotes inside an input are not shell quoting: the command is split on whitespace only.
  t:expect(table.concat(w.argv()[1], "|")):equals(table.concat({ "go", "test", "./pkg/...", "-coverprofile=coverage/cover.out", "-run", "'TestA'" }, "|"))
  local v = world(t)
  v.run("vet", { INPUT_VET_COMMAND = "go vet", INPUT_VET_ARGS = "" })
  t:expect(joined(v.argv()[1])):equals("go vet")
  t:expect(#v.argv()[1], "empty args add no argument"):equals(2)
end)

-- ── build status ─────────────────────────────────────────────────────────────────────────────

prova.test("build-status is success when the job succeeded, failure otherwise", opts({ D .. "build-status" }), function(t)
  local w = world(t)
  t:expect(w.run("status", { JOB_STATUS = "success" }).raw):equals("status=success\n")
  t:expect(w.run("status", { JOB_STATUS = "failure" }).raw):equals("status=failure\n")
  t:expect(w.run("status", { JOB_STATUS = "cancelled" }).raw):equals("status=failure\n")
end)
