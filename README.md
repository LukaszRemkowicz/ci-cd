# ci-cd

Shared reusable GitHub Actions workflows for application repositories.

## Workflows

- `.github/workflows/python-quality-uv.yml`
  Reusable Python quality workflow with explicit formatter, lint, and type-check commands.
- `.github/workflows/python-tests-uv.yml`
  Reusable Python test workflow with optional Postgres.
- `.github/workflows/node-quality.yml`
  Reusable Node quality workflow for frontend projects.
- `.github/workflows/node-tests.yml`
  Reusable Node test workflow for frontend projects.
- `.github/workflows/codeql.yml`
  Reusable CodeQL analysis workflow with multi-language and optional config file support.
- `.github/workflows/trivy-scan.yml`
  Reusable Trivy SARIF scan workflow.
- `.github/workflows/version-check.yml`
  Reusable `VERSION` bump validation for pull requests.
- `.github/workflows/release-tag.yml`
  Reusable tag creation workflow based on the repository `VERSION` file.
- `.github/workflows/pyproject-version-check.yml`
  Experimental `[project].version` bump validation for pull requests.
- `.github/workflows/pyproject-release-tag.yml`
  Experimental tag creation workflow based on `[project].version`.
- `.github/workflows/branch-protection.yml`
  Reusable branch protection rules for pull requests.
- `.github/workflows/pr-status.yml`
  Reusable pull request status comment workflow.

## Self-hosted runner

`runner/` holds an ephemeral self-hosted Actions runner in Docker, for the
private application repositories. Jobs reach it with
`runs-on: [self-hosted, starligner]`; jobs that need Docker use
`runs-on: [self-hosted, starligner-docker]`.

- `runner/Dockerfile` builds one image for arm64 and x86_64: Debian, the
  Actions runner, and the system tools and libraries the application test
  suites need (Qt libraries, ImageMagick 7, Trivy, Node, `gh`, `unzip`).
  Python (through uv: `actions/setup-python` has no builds for Debian), Node
  versions and Deno come from the workflows' setup actions.
- `runner/run.sh` runs on the host. For each job it fetches a single-use
  (JIT) registration from GitHub and starts a fresh container, which takes
  one job and is removed. No runner token is stored anywhere. The image is
  rebuilt at every start (Docker's cache keeps that fast); `--build` is
  still accepted and does nothing extra.
- Each spec gets its own loop with its own CPU and memory limits:

```bash
bash runner/run.sh                    # the default specs
bash runner/run.sh owner/repo:4:4g    # repository:CPUS:MEMORY
bash runner/run.sh owner/repo:4:6g:docker  # the same, with its own Docker daemon
bash runner/run.sh owner/repo:4:4g:astrolapse  # with the runner label `astrolapse`
```

The defaults are `LukaszRemkowicz/starligner:6:6g`,
`LukaszRemkowicz/starligner-platform:1:2g` and
`LukaszRemkowicz/starligner-platform:2:3g:docker`.

A runner registers with the label `starligner` unless the spec ends in
another one (`owner/repo:CPUS:MEMORY[:docker][:LABEL]`). Give the label the
repository's jobs ask for in `runs-on`, or the runner registers and then gets
no jobs: `LukaszRemkowicz/AstrolapseLab:1:3g:astrolapse`,
`LukaszRemkowicz/meteor-forge:4:6g:meteor-forge`. Unlike the Compose runner
below, a `run.sh` runner for meteor-forge keeps no uv package cache between
jobs.

The optional fourth field `docker` gives each container its own Docker daemon
(Docker-in-Docker), for jobs that start containers. Such a runner registers
with the label `starligner-docker` (not `starligner`; `<LABEL>-docker` with a
label field) and the container name
gets a `-docker` suffix (`ci-<owner>-<repo>-docker`), so only the job that
asks for it runs privileged. Its images are kept in a volume per repository
(`ci-docker-<owner>-<repo>`), so they are pulled once; containers, networks
and volumes of earlier jobs are removed at start, and images and build cache
older than 30 days are pruned. A privileged job can get root on the Docker
host (the Docker Desktop VM or the Linux machine) and change the cached
images. Serve only repositories whose every pull request author you trust.

Each spec gets its own CPU cores, in the order of the specs (first spec
cores 0..c1-1, the next c1.., and so on); the launcher exits if the specs need
more cores than the Docker host has, and warns if their memory exceeds the
host's. Each spec has one fixed container name, `ci-<owner>-<repo>`, and the
launcher refuses duplicate names and a name that is already running (a second
launcher). Stopping the launcher (Ctrl-C, SIGTERM, SIGHUP) stops its
containers, with a 90 s stop timeout. A loop whose container ends within 15 s
(or whose registration fails) waits 5, 10, 20, 40, then 60 s between tries; a
longer run resets the wait to 5 s.

Requirements on the host: Docker (buildx is not required; the defaults need
at least 9 CPUs and about 11 GB of memory, or pass smaller specs), `gh`
logged in with admin rights on every served repository, and enough free
space in Docker's disk for the jobs. When no launcher runs, the jobs wait in
the queue; GitHub cancels them after 24 hours.

**Serve private repositories only.** The runner runs the code of every pull
request in the repositories it serves. On a public repository any fork
could run its code on the host, so the launcher checks that each repository
is private, at start and before every registration, and refuses otherwise.
This repository is public, so its own workflows never use the self-hosted
runner.

### Docker Compose

`runner/compose/docker-compose.yml` runs the same image without `run.sh`: one
container per runner, which Docker brings back by itself (after every job,
and whenever Docker starts).

| Container | Repository | Label | CPUs | Memory |
|---|---|---|---|---|
| `runner-starligner` | `starligner` | `starligner` | 0-5 | 6g |
| `runner-platform` | `starligner-platform` | `starligner` | 6 | 2g |
| `runner-astrolapse` | `AstrolapseLab` | `astrolapse` | 12-15 | 6g |
| `runner-meteor-forge` | `meteor-forge` | `meteor-forge` | 8-11 | 6g |

Each start runs `runner/compose/entrypoint.sh` (copied into the image),
which takes one job: it wipes what the previous job left (`/home/runner`,
`/tmp`, and anything else owned by `runner`), checks that the repository is private, fetches a single-use (JIT)
registration with `RUNNER_GITHUB_TOKEN` and hands over to `entrypoint.sh`
without the token. When the job ends the container exits and
`restart: unless-stopped` starts it again. GitHub names the runners
`pc-starligner-<time>-<n>`, `pc-platform-<time>-<n>`, `pc-astrolapse-<time>-<n>` and
`pc-meteor-forge-<time>-<n>`. Jobs that need
Docker (`starligner-docker`) do not run here but in the VM below.

`runner-meteor-forge` keeps uv's package cache in the volume
`meteor-forge-uv-cache`, mounted at `/cache/uv` with `UV_CACHE_DIR` pointing
there, so PyTorch and the other packages are downloaded once instead of in
every job. The entrypoint leaves that volume in place and hands it to
`runner`. A job can change what later jobs install from it; this is the same
trust as for the other runners. `docker volume rm meteor-forge-uv-cache`
(with the container stopped) empties it.

Start or update, from `runner/compose/`:

```bash
doppler run -p <project> -c <config> -- docker compose up -d --build
```

Every compose command there needs the token, so run it through Doppler as
above (`... -- docker compose down`), or stop without it:
`docker stop runner-starligner runner-platform runner-astrolapse runner-meteor-forge`
(`docker start` brings them back). Logs: `docker logs runner-starligner`.
The script is part of the image: after changing it run the start command
again (with `--build`).

`RUNNER_GITHUB_TOKEN` is a fine-grained personal access token limited to the
served repositories, with repository permission Administration: read and
write (needed to create runner registrations). Docker keeps it in the
container configuration, so restarts need no Doppler; after a new token run
the command above again. When it expires the containers keep restarting
with "not readable with the token" in their log and jobs wait in the queue.
Anyone who can read the Docker configuration on the host can read the
token and administer those repositories. Jobs cannot: the containers are not
privileged and the runner processes do not get the token. That is why no
privileged (Docker-in-Docker) runner may join this compose file: it would be
root on the Docker host and could read every container's configuration.

Docker must start with the machine (Docker Desktop: "Start Docker Desktop
when you sign in"), since nothing else starts the runners.

### Hyper-V VM (`starligner-docker`)

Jobs that start their own containers (the platform service tests, with a
local Supabase stack) need a Docker daemon, which in a container means
privileged mode. They run instead in a Hyper-V VM on the same PC
(`runner/vm/`), as the persistent runner `pc-platform-docker` of
`starligner-platform`, with Docker installed in the VM itself.

- No admin token in the VM. The runner was registered once, from outside,
  with a one-hour registration token; it keeps only its own runner
  credentials, which can take jobs and nothing else.
- The VM reaches the internet through its own NAT switch (`ci-runner`,
  10.77.0.0/24) and not this PC: the firewall rule `ci-runner-block` drops
  its connections to every address of the PC. Other devices on the LAN stay
  reachable.
- It is persistent: a job's leftovers stay for the next one, except Docker
  containers, networks and volumes, which `/opt/runner-hooks/job-started.sh`
  removes before every job.
- Hyper-V starts it with Windows, before anyone signs in.

Create it (PowerShell as administrator, Docker running, in a folder holding
`create-vm.ps1`):

1. Download `noble-server-cloudimg-amd64.img` from
   https://cloud-images.ubuntu.com/noble/current/ as `noble.img`, and check
   it against `SHA256SUMS` there.
2. Make `seed.iso` (volume label `CIDATA`) from `user-data`, with
   `__SSH_KEY__` replaced by your public SSH key, `network-config`, and a
   `meta-data` file with `instance-id: ci-runner-1`. On macOS:
   `hdiutil makehybrid -iso -joliet -default-volume-name cidata -o seed.iso <folder>`.
3. Run `create-vm.ps1`, then wait until `ssh ciadmin@10.77.0.2` (from the PC)
   works and `cloud-init status` says `done`.
4. Register the runner, with a token that may administer the repository:

```bash
gh api -X POST repos/LukaszRemkowicz/starligner-platform/actions/runners/registration-token --jq .token \
  | ssh ciadmin@10.77.0.2 'read -r T; sudo -u runner env T="$T" bash -c "cd ~/actions-runner && ./config.sh --unattended --url https://github.com/LukaszRemkowicz/starligner-platform --token \"\$T\" --name pc-platform-docker --labels starligner-docker --replace"; sudo bash -c "cd /home/runner/actions-runner && ./svc.sh install runner && ./svc.sh start"'
```

Run `create-vm.ps1` again when the PC's LAN address changes, so that the
firewall rule covers the new one.

## Workflow Contracts

The shared workflows are called from application repositories with:

```yaml
jobs:
  some-job:
    uses: LukaszRemkowicz/ci-cd/.github/workflows/<workflow>.yml@main
    with:
      ...
```

The sections below describe the supported `with:` inputs for each reusable
workflow.

### `python-quality-uv.yml`

Use for Python quality checks with explicit formatter, lint, and type-check
commands instead of pre-commit.

The workflow installs project dependencies and runs the shared quality commands
through `uv run`.

Inputs:
- `python_version`
  Python version for the runner.
- `working_directory`
  Directory where the commands should run.

The shared workflow runs these quality commands:
- `uv run isort . --settings-path pyproject.toml --profile black --check-only`
- `uv run black . --config pyproject.toml --check`
- `uv run flake8 . --exclude migrations --toml-config pyproject.toml`
- `uv run ruff check . --config pyproject.toml`
- `uv run mypy .`

Example:

```yaml
jobs:
  backend-quality:
    uses: LukaszRemkowicz/ci-cd/.github/workflows/python-quality-uv.yml@main
    with:
      working_directory: backend
```

### `python-tests-uv.yml`

Use for Python projects that run through `uv` and may optionally require a
Postgres service in CI.

The workflow installs project dependencies and then runs the configured test
command.

Inputs:
- `python_version`
  Python version for the runner.
- `working_directory`
  Directory where the commands should run.
- `postgres_enabled`
  Set `true` when the project requires Postgres in CI.
- `postgres_image`
  Postgres image to run when enabled.
- `postgres_db`
  Database name for the Postgres service.
- `postgres_user`
  Postgres user for the service.
- `postgres_password`
  Postgres password for the service.
- `postgres_port`
  Host port to expose Postgres on.
- `test_command`
  Command used to run tests. Defaults to `uv run pytest`.
- `setup_command`
  Optional command run after dependencies are installed and before the
  tests, for example a script that installs system packages. Empty by
  default; the step is then skipped.
  The value runs as shell code: pass a fixed command, never untrusted
  values such as `github.event.*` fields.

Important:
- project-specific env stays in the caller repo
- secrets stay in the caller repo
- this shared workflow provides mechanics, not project configuration

Example:

```yaml
jobs:
  backend-tests:
    uses: LukaszRemkowicz/ci-cd/.github/workflows/python-tests-uv.yml@main
    with:
      working_directory: backend
      postgres_enabled: true
      postgres_db: test_db
      postgres_user: postgres
      postgres_password: postgres
      postgres_port: "5432"
      test_command: uv run pytest
    secrets: inherit
```

### `node-quality.yml`

Use for frontend or other Node-based quality checks.

Inputs:
- `node_version`
  Node.js version for the runner.
- `working_directory`
  Directory where Node commands should run.
- `cache_dependency_path`
  Dependency file path used for npm cache invalidation.
- `install_command`
  Command used to install dependencies.
- `lint_command`
  Command used to run linting.
- `format_check_command`
  Command used to run formatting checks.
- `type_check_command`
  Command used to run type checks.

Example:

```yaml
jobs:
  frontend-quality:
    uses: LukaszRemkowicz/ci-cd/.github/workflows/node-quality.yml@main
    with:
      node_version: "24"
      working_directory: frontend
      cache_dependency_path: frontend/package-lock.json
      install_command: npm ci
      lint_command: npm run lint
      format_check_command: npm run format:check
      type_check_command: npx tsc --noEmit
```

### `node-tests.yml`

Use for frontend or other Node-based test checks.

Inputs:
- `node_version`
  Node.js version for the runner.
- `working_directory`
  Directory where Node commands should run.
- `cache_dependency_path`
  Dependency file path used for npm cache invalidation.
- `install_command`
  Command used to install dependencies.
- `test_command`
  Command used to run tests.
- `test_environment`
  Optional multiline `KEY=VALUE` pairs exported before the test command runs.
- `runs_on`
  JSON runner label or label array for `runs-on`. Default `"ubuntu-latest"`;
  for the self-hosted runner pass `'["self-hosted","starligner"]'`, or
  `'["self-hosted","starligner-docker"]'` for a job that needs Docker.
- `timeout_minutes`
  Job timeout in minutes. Default `360` (GitHub's default).

### `codeql.yml`

Use for CodeQL analysis.

Inputs:
- `languages_json`
  JSON array of languages, for example `["python"]` or
  `["javascript","python"]`.
- `config_file`
  Optional CodeQL config file path in the caller repo.

Examples:

```yaml
jobs:
  analyze:
    uses: LukaszRemkowicz/ci-cd/.github/workflows/codeql.yml@main
    with:
      languages_json: '["python"]'
```

```yaml
jobs:
  analyze:
    uses: LukaszRemkowicz/ci-cd/.github/workflows/codeql.yml@main
    with:
      languages_json: '["javascript","python"]'
      config_file: .github/codeql-config.yml
```

### `trivy-scan.yml`

Use for reusable Trivy filesystem scanning. By default, the workflow uploads
SARIF results to GitHub Code Scanning. Repositories without GitHub Code
Security can disable the upload and make Trivy fail the job when matching
findings are detected.

Inputs:
- `scan_path`
  Path to scan.
- `severity`
  Comma-separated severities to include.
- `output_file`
  SARIF output file name.
- `category`
  SARIF category label.
- `upload_sarif`
  Whether to upload SARIF results to GitHub Code Scanning. Defaults to `true`.
  Set to `false` for private repositories without GitHub Code Security; Trivy
  then prints a table and exits with code 1 for matching findings.
- `trivy_image`
  Trivy container image to use.

Example for a private repository without GitHub Code Security:

```yaml
jobs:
  trivy-scan:
    permissions:
      actions: read
      contents: read
    uses: LukaszRemkowicz/ci-cd/.github/workflows/trivy-scan.yml@main
    with:
      upload_sarif: false
```

### `version-check.yml`

Use to require a version bump on pull requests. The check reads the `version`
field from `package.json` or the full value from a plain-text `VERSION` file.

Inputs:
- `version_file`
  Version file path.
- `base_branch`
  Base branch that should trigger the check.
- `head_branch`
  Head branch that should trigger the check.

### `release-tag.yml`

Use for creating release tags after changes land on `main`. The version is read
from the `version` field of `package.json` or from a plain-text `VERSION` file.

Inputs:
- `version_file`
  Version file path.
- `tag_prefix`
  Tag prefix, usually `v`.

### `pyproject-version-check.yml`

Use for validating a static `[project].version` in `pyproject.toml` on release
pull requests. Existing `VERSION`-based workflows remain unchanged.

Inputs:
- `pyproject_file`
  Path to `pyproject.toml`. Defaults to the repository root.
- `base_branch`
  Base branch that should trigger the check.
- `head_branch`
  Head branch that should trigger the check.

The version must be a static `MAJOR.MINOR.PATCH` string. Dynamic versions are
not supported.

### `pyproject-release-tag.yml`

Use for creating release tags from a static `[project].version` after changes
land on `main`. Existing `VERSION`-based workflows remain unchanged.

Inputs:
- `pyproject_file`
  Path to `pyproject.toml`. Defaults to the repository root.
- `tag_prefix`
  Tag prefix, usually `v`.

### `branch-protection.yml`

Use for branch-source policy on pull requests.

Inputs:
- `target_branch`
  Protected base branch.
- `allowed_exact_branches`
  Comma-separated exact branch names allowed to merge into the target branch.
- `allowed_pattern_branches`
  Comma-separated regex patterns allowed to merge into the target branch.

### `pr-status.yml`

Use for posting or updating a PR summary comment.

Inputs:
- `status_items_json`
  JSON object mapping labels to job results.
- `success_message`
  Message appended when all items are successful.
- `failure_message`
  Message appended when any item fails.

Example:

```yaml
jobs:
  pr-status:
    needs: [quality-and-tests]
    if: always()
    uses: LukaszRemkowicz/ci-cd/.github/workflows/pr-status.yml@main
    with:
      status_items_json: >-
        {"CI (quality, tests, docker build)":"${{ needs.quality-and-tests.result }}"}
      success_message: All service CI checks passed.
      failure_message: Service CI failed. Please review the workflow logs.
```

## Notes

- Keep project-specific environment values in the application repository.
- Prefer thin workflow wrappers in application repos and reusable logic here.
- Keep project-specific release and deployment logic in the application repo unless the release contract is truly shared.
