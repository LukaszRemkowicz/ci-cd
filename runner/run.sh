#!/usr/bin/env bash
# Host launcher for the ephemeral self-hosted runner. Needs Docker and `gh` logged in with
# admin rights on each repository it serves.
# Start:  bash runner/run.sh [--build] [owner/repo:CPUS:MEMORY[:docker] ...]
# Field `docker` gives the container its own Docker daemon and runs it privileged.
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

serve() {
  local repo="$1" cpus="$2" memory="$3" dind="${4:-}" cfg opts=()
  if [[ "$dind" == docker ]]; then
    opts=(--privileged -e DIND=1 -v "ci-docker-${repo#*/}:/var/lib/docker")
  fi
  while true; do
    if cfg="$(gh api -X POST "repos/$repo/actions/runners/generate-jitconfig" \
        -f name="$(hostname)-$(date +%s)" -F runner_group_id=1 \
        -f 'labels[]=self-hosted' -f 'labels[]=starligner' --jq .encoded_jit_config)"; then
      RUNNER_JITCONFIG="$cfg" docker run --rm --cpuset-cpus "0-$((cpus - 1))" --memory "$memory" \
        -e RUNNER_JITCONFIG ${opts[@]+"${opts[@]}"} "$image" || true
    fi
    sleep 5
  done
}

trap 'kill 0' EXIT
for spec in "$@"; do
  IFS=: read -r repo cpus memory dind <<< "$spec"
  serve "$repo" "$cpus" "$memory" "$dind" &
done
wait
