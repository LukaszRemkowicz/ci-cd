#!/usr/bin/env bash
# Host launcher for the ephemeral self-hosted runner. Needs Docker and `gh` logged in with
# admin rights on each repository it serves.
# Start:  bash runner/run.sh [owner/repo:CPUS:MEMORY[:docker] ...]
# Field `docker` gives the container its own Docker daemon and runs it privileged; such a
# runner has the label `starligner-docker` (not `starligner`), so only jobs that ask for it
# run privileged.
# Each spec gets its own CPU cores (in spec order) and one fixed container name
# `ci-<owner>-<repo>` (`-docker` appended for a docker spec); stopping this launcher stops its
# containers. The image is rebuilt at every start (Docker's cache makes that fast).
# Without specs it serves the defaults below. Each loop turn fetches a single-use JIT
# registration and runs one job in a fresh container with those CPU and memory limits.
# Private repositories only: on a public one any fork's pull request could run its code here.
#
# bash runner/run.sh --on-demand [spec ...]  serves only the jobs that are waiting, then exits.
# With nothing waiting it exits at once, without Docker, so a scheduler can start it every
# minute. It takes a job that has waited MIN_WAIT seconds (default 180: another machine's
# runner goes first) and stops a container that got no job within two minutes.
# QUEUE_TOKEN: optional token for reading the queue, when GH_TOKEN has no "Actions: Read".
set -euo pipefail
cd "$(dirname "$0")"

image=starligner-ci-runner
on_demand=
if [[ "${1:-}" == "--on-demand" ]]; then on_demand=1; shift; fi
[[ "${1:-}" == "--build" ]] && shift  # accepted for compatibility: the image is always rebuilt
(($#)) || set -- LukaszRemkowicz/starligner:6:6g LukaszRemkowicz/starligner-platform:1:2g \
  LukaszRemkowicz/starligner-platform:2:3g:docker

# True when a job for this spec has been queued for MIN_WAIT seconds. Runs older than a day are
# skipped: GitHub cancels their jobs, but can leave a run listed as queued.
job_waiting() {
  local repo="$1" label=starligner status runs run n
  [[ "${2:-}" == docker ]] && label=starligner-docker
  for status in queued in_progress; do
    runs="$(GH_TOKEN="${QUEUE_TOKEN:-${GH_TOKEN:-}}" gh api "repos/$repo/actions/runs?status=$status&per_page=100" \
      --jq '.workflow_runs[] | select(now - (.run_started_at | fromdateiso8601) < 86400) | .id')" \
      || { echo "could not read the job queue of $repo" >&2; return 1; }
    for run in $runs; do
      n="$(GH_TOKEN="${QUEUE_TOKEN:-${GH_TOKEN:-}}" gh api "repos/$repo/actions/runs/$run/jobs?per_page=100" \
        --jq "[.jobs[] | select(.status == \"queued\" and (.labels | index(\"$label\"))
              and now - (.created_at | fromdateiso8601) >= ${MIN_WAIT:-180})] | length")" || return 1
      ((n == 0)) || return 0
    done
  done
  return 1
}

if [[ -n "$on_demand" ]]; then
  found=
  for spec in "$@"; do
    IFS=: read -r repo _ _ dind <<< "$spec"
    if job_waiting "$repo" "$dind"; then found=1; break; fi
  done
  [[ -n "$found" ]] || exit 0
fi

# Validate every spec and give each its own core range, in order.
ncpu="$(docker info --format '{{.NCPU}}')"
next=0
mem=0
ranges=()
names=()
repos=()
for spec in "$@"; do
  if [[ ! "$spec" =~ ^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+):([0-9]+):([0-9]+)([mgk])(:docker)?$ ]]; then
    echo "bad spec '$spec': expected owner/repo:CPUS:MEMORY[:docker], e.g. owner/repo:4:4g" >&2; exit 1
  fi
  c="${BASH_REMATCH[2]}"
  ((c > 0)) || { echo "bad spec '$spec': CPUS must be at least 1" >&2; exit 1; }
  case "${BASH_REMATCH[4]}" in k) u=1024 ;; m) u=1048576 ;; g) u=1073741824 ;; esac
  mem=$((mem + BASH_REMATCH[3] * u))
  n="ci-${BASH_REMATCH[1]//\//-}${BASH_REMATCH[5]:+-docker}"
  for other in ${names[@]+"${names[@]}"}; do
    [[ "$other" != "$n" ]] || { echo "two specs would use the container name $n" >&2; exit 1; }
  done
  names+=("$n")
  repos+=("${BASH_REMATCH[1]}")
  ranges+=("$next-$((next + c - 1))")
  next=$((next + c))
done
((next <= ncpu)) || { echo "specs need $next CPUs but the Docker host has $ncpu" >&2; exit 1; }
total="$(docker info --format '{{.MemTotal}}')"
if ((mem > total)); then
  echo "warning: specs ask for $((mem >> 20)) MiB of memory but the Docker host has $((total >> 20)) MiB" >&2
fi

# Serve private repositories only.
for repo in $(printf '%s\n' "${repos[@]}" | sort -u); do
  [[ "$(gh api "repos/$repo" --jq .private)" == true ]] \
    || { echo "$repo is not private (or not readable): refusing to serve it" >&2; exit 1; }
done
for n in "${names[@]}"; do
  [[ -z "$(docker ps -q --filter "name=^/$n\$")" ]] \
    || { echo "container $n is already running: another launcher is serving it" >&2; exit 1; }
done

docker build -t "$image" .

# Stop container $1 (runner $3 of repository $2) when it has no job after two minutes: another
# runner took the job. The registration is deleted first: GitHub refuses that for a runner with
# a job, so a job handed over at that moment keeps its container. Refused: try again later.
stop_if_idle() {
  local tries=0
  while sleep 5; do
    [[ "$(docker top "$1" 2>/dev/null)" != *Runner.Worker* ]] || return 0
    tries=$((tries + 1))
    if ((tries % 24 == 0)) && gh api -X DELETE "repos/$2/actions/runners/$3" --silent; then
      echo "$1: no job within two minutes, stopping it"
      docker stop -t 90 "$1" >/dev/null 2>&1 || true
      return 0
    fi
  done
}

# One registration and one container, for one job. Returns 1 when it ended within 15 s (or
# never started) and 2 when the repository is not private any more.
run_one() {
  local repo="$1" cpuset="$2" memory="$3" dind="${4:-}" name="$5" reg priv started=$SECONDS watcher
  local labels=(-f 'labels[]=self-hosted' -f 'labels[]=starligner') opts=()
  if [[ "$dind" == docker ]]; then
    labels=(-f 'labels[]=self-hosted' -f 'labels[]=starligner-docker')
    opts=(--privileged -e DIND=1 -v "ci-docker-${repo/\//-}:/var/lib/docker")
  fi
  # Only a killed launcher can leave a container of this exact name behind.
  docker rm -f "$name" >/dev/null 2>&1 || true
  if ! priv="$(gh api "repos/$repo" --jq .private)"; then
    echo "could not get a runner registration for $repo" >&2
  elif [[ "$priv" != true ]]; then
    echo "$repo is not private any more: no longer serving it" >&2; return 2
  elif reg="$(gh api -X POST "repos/$repo/actions/runners/generate-jitconfig" \
      -f name="$(hostname)-$(date +%s)" -F runner_group_id=1 \
      "${labels[@]}" --jq '"\(.runner.id) \(.encoded_jit_config)"')"; then
    started=$SECONDS
    if [[ -n "$on_demand" ]]; then stop_if_idle "$name" "$repo" "${reg%% *}" & fi
    # The runner's run.sh traps SIGTERM/SIGINT only with RUNNER_MANUALLY_TRAP_SIG.
    RUNNER_JITCONFIG="${reg#* }" docker run --rm --name "$name" --cpuset-cpus "$cpuset" --memory "$memory" \
      -e RUNNER_JITCONFIG -e RUNNER_MANUALLY_TRAP_SIG=1 ${opts[@]+"${opts[@]}"} "$image" || true
    for watcher in $(jobs -pr); do kill "$watcher" 2>/dev/null || true; done
  else
    echo "could not get a runner registration for $repo" >&2
  fi
  ((SECONDS - started >= 15))
}

serve() {
  local rc delay=5
  while true; do
    rc=0
    run_one "$@" || rc=$?
    ((rc != 2)) || return 0
    if ((rc == 1)); then
      echo "$1: ended within 15 s, waiting $delay s before the next try" >&2
      sleep "$delay"
      ((delay = delay >= 60 ? 60 : delay * 2 > 60 ? 60 : delay * 2))
    else
      delay=5
      sleep 5
    fi
  done
}

# Run one container at a time per spec while its jobs wait; return when no container runs and
# no job waits. A spec whose container failed is left to the next start of this script.
serve_waiting() {
  local _ i spec repo memory dind busy failed=()
  while true; do
    busy=
    i=0
    for spec in "$@"; do
      IFS=: read -r repo _ memory dind <<< "$spec"
      if [[ -n "${pids[i]:-}" ]] && ! kill -0 "${pids[i]}" 2>/dev/null; then
        wait "${pids[i]}" || failed[i]=1
        pids[i]=
      fi
      if [[ -z "${pids[i]:-}" && -z "${failed[i]:-}" ]] && job_waiting "$repo" "$dind"; then
        run_one "$repo" "${ranges[i]}" "$memory" "$dind" "${names[i]}" &
        pids[i]=$!
      fi
      [[ -z "${pids[i]:-}" ]] || busy=1
      i=$((i + 1))
    done
    [[ -n "$busy" ]] || return 0
    for _ in $(seq 20); do sleep 1; done  # short sleeps: a stop signal acts between them
  done
}

pids=()
stop_all() {
  trap - EXIT INT TERM HUP
  local pid
  for pid in ${pids[@]+"${pids[@]}"}; do [[ -z "$pid" ]] || kill "$pid" 2>/dev/null || true; done
  for n in "${names[@]}"; do docker stop -t 90 "$n" >/dev/null 2>&1 & done
  wait 2>/dev/null
}
trap stop_all EXIT
trap 'exit 143' INT TERM HUP
if [[ -n "$on_demand" ]]; then serve_waiting "$@"; exit 0; fi
i=0
for spec in "$@"; do
  IFS=: read -r repo _ memory dind <<< "$spec"
  serve "$repo" "${ranges[i]}" "$memory" "$dind" "${names[i]}" &
  pids+=($!)
  i=$((i + 1))
done
wait
