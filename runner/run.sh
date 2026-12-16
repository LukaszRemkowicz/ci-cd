#!/usr/bin/env bash
# Host launcher for the ephemeral self-hosted runner. Needs Docker and `gh` logged in with
# admin rights on each repository it serves.
# Start:  bash runner/run.sh [--build] [owner/repo:CPUS:MEMORY[:docker] ...]
# Field `docker` gives the container its own Docker daemon and runs it privileged.
# Each repository gets its own CPU cores (in spec order) and one fixed container name
# `ci-<owner>-<repo>`; stopping this launcher stops its containers.
# Without repositories it serves the two defaults below. Each loop turn fetches a single-use
# JIT registration and runs one job in a fresh container with those CPU and memory limits.
# Serve private repositories only: on a public one any fork's pull request could run its
# code on this machine.
set -euo pipefail
cd "$(dirname "$0")"

image=starligner-ci-runner
if [[ "${1:-}" == "--build" ]]; then shift; build=1; fi
if [[ -n "${build:-}" ]] || ! docker image inspect "$image" >/dev/null 2>&1; then
  docker build -t "$image" .
fi
(($#)) || set -- LukaszRemkowicz/starligner:6:6g LukaszRemkowicz/starligner-platform:2:3g:docker

# Validate every spec and give each its own core range, in order.
ncpu="$(docker info --format '{{.NCPU}}')"
next=0
ranges=()
names=()
for spec in "$@"; do
  if [[ ! "$spec" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+:([0-9]+):[0-9]+[mgk](:docker)?$ ]]; then
    echo "bad spec '$spec': expected owner/repo:CPUS:MEMORY[:docker], e.g. owner/repo:4:4g" >&2; exit 1
  fi
  c="${BASH_REMATCH[1]}"
  ((c > 0)) || { echo "bad spec '$spec': CPUS must be at least 1" >&2; exit 1; }
  ranges+=("$next-$((next + c - 1))")
  names+=("ci-${spec%%:*}")
  next=$((next + c))
done
((next <= ncpu)) || { echo "specs need $next CPUs but the Docker host has $ncpu" >&2; exit 1; }
names=("${names[@]//\//-}")

serve() {
  local repo="$1" cpuset="$2" memory="$3" dind="${4:-}" name="$5" cfg started opts=()
  if [[ "$dind" == docker ]]; then
    opts=(--privileged -e DIND=1 -v "ci-docker-${repo/\//-}:/var/lib/docker")
  fi
  while true; do
    # A container of this exact name can only be left over from a killed launcher.
    docker rm -f "$name" >/dev/null 2>&1 || true
    started=$SECONDS
    if cfg="$(gh api -X POST "repos/$repo/actions/runners/generate-jitconfig" \
        -f name="$(hostname)-$(date +%s)" -F runner_group_id=1 \
        -f 'labels[]=self-hosted' -f 'labels[]=starligner' --jq .encoded_jit_config)"; then
      started=$SECONDS
      # The runner's run.sh traps SIGTERM/SIGINT only with RUNNER_MANUALLY_TRAP_SIG.
      RUNNER_JITCONFIG="$cfg" docker run --rm --name "$name" --cpuset-cpus "$cpuset" --memory "$memory" \
        -e RUNNER_JITCONFIG -e RUNNER_MANUALLY_TRAP_SIG=1 ${opts[@]+"${opts[@]}"} "$image" || true
    fi
    if ((SECONDS - started < 30)); then
      echo "$repo: container ended within 30 s, waiting 60 s before the next try" >&2
      sleep 60
    else
      sleep 5
    fi
  done
}

stop_all() {
  trap - EXIT INT TERM HUP
  for n in "${names[@]}"; do docker stop -t 25 "$n" >/dev/null 2>&1 & done
  wait
  kill 0
}
trap stop_all EXIT
trap 'exit 143' INT TERM HUP
i=0
for spec in "$@"; do
  IFS=: read -r repo _ memory dind <<< "$spec"
  serve "$repo" "${ranges[i]}" "$memory" "$dind" "${names[i]}" &
  i=$((i + 1))
done
wait
