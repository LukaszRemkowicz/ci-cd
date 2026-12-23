#!/usr/bin/env bash
# Host launcher for the ephemeral self-hosted runner. Needs Docker and `gh` logged in with
# admin rights on each repository it serves.
# Start:  bash runner/run.sh [owner/repo:CPUS:MEMORY[:docker][:LABEL] ...]
# LABEL is the runner label the repository's jobs ask for in `runs-on` (default `starligner`).
# Field `docker` gives the container its own Docker daemon and runs it privileged; such a
# runner has the label `<LABEL>-docker` (not `<LABEL>`), so only jobs that ask for it
# run privileged.
# Each spec gets its own CPU cores (in spec order) and one fixed container name
# `ci-<owner>-<repo>` (`-docker` appended for a docker spec); stopping this launcher stops its
# containers. The image is rebuilt at every start (Docker's cache makes that fast).
# Without specs it serves the defaults below. Each loop turn fetches a single-use JIT
# registration and runs one job in a fresh container with those CPU and memory limits.
# Private repositories only: on a public one any fork's pull request could run its code here.
set -euo pipefail
cd "$(dirname "$0")"

image=starligner-ci-runner
[[ "${1:-}" == "--build" ]] && shift  # accepted for compatibility: the image is always rebuilt
(($#)) || set -- LukaszRemkowicz/starligner:6:6g LukaszRemkowicz/starligner-platform:1:2g \
  LukaszRemkowicz/starligner-platform:2:3g:docker

# Validate every spec and give each its own core range, in order.
ncpu="$(docker info --format '{{.NCPU}}')"
next=0
mem=0
ranges=()
names=()
repos=()
for spec in "$@"; do
  if [[ ! "$spec" =~ ^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+):([0-9]+):([0-9]+)([mgk])(:docker)?(:[A-Za-z0-9_.-]+)?$ ]]; then
    echo "bad spec '$spec': expected owner/repo:CPUS:MEMORY[:docker][:LABEL], e.g. owner/repo:4:4g" >&2; exit 1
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

serve() {
  local repo="$1" cpuset="$2" memory="$3" dind="${4:-}" name="$5" label="${6:-starligner}"
  local cfg priv started delay=5 opts=()
  if [[ "$dind" == docker ]]; then
    label+=-docker
    opts=(--privileged -e DIND=1 -v "ci-docker-${repo/\//-}:/var/lib/docker")
  fi
  while true; do
    # Only a killed launcher can leave a container of this exact name behind.
    docker rm -f "$name" >/dev/null 2>&1 || true
    started=$SECONDS
    if ! priv="$(gh api "repos/$repo" --jq .private)"; then
      echo "could not get a runner registration for $repo" >&2
    elif [[ "$priv" != true ]]; then
      echo "$repo is not private any more: no longer serving it" >&2; return
    elif cfg="$(gh api -X POST "repos/$repo/actions/runners/generate-jitconfig" \
        -f name="starligner-runner-$(date +%s)-$RANDOM" -F runner_group_id=1 \
        -f 'labels[]=self-hosted' -f "labels[]=$label" --jq .encoded_jit_config)"; then
      started=$SECONDS
      # The runner's run.sh traps SIGTERM/SIGINT only with RUNNER_MANUALLY_TRAP_SIG.
      RUNNER_JITCONFIG="$cfg" docker run --rm --name "$name" --cpuset-cpus "$cpuset" --memory "$memory" \
        -e RUNNER_JITCONFIG -e RUNNER_MANUALLY_TRAP_SIG=1 ${opts[@]+"${opts[@]}"} "$image" || true
    else
      echo "could not get a runner registration for $repo" >&2
    fi
    if ((SECONDS - started < 15)); then
      echo "$repo: ended within 15 s, waiting $delay s before the next try" >&2
      sleep "$delay"
      ((delay = delay >= 60 ? 60 : delay * 2 > 60 ? 60 : delay * 2))
    else
      delay=5
      sleep 5
    fi
  done
}

pids=()
stop_all() {
  trap - EXIT INT TERM HUP
  kill ${pids[@]+"${pids[@]}"} 2>/dev/null || true
  for n in "${names[@]}"; do docker stop -t 90 "$n" >/dev/null 2>&1 & done
  wait 2>/dev/null
}
trap stop_all EXIT
trap 'exit 143' INT TERM HUP
i=0
for spec in "$@"; do
  IFS=: read -r repo _ memory dind label <<< "$spec"
  [[ "$dind" == docker ]] || { label="$dind"; dind=; }  # the fourth field is the label
  serve "$repo" "${ranges[i]}" "$memory" "$dind" "${names[i]}" "$label" &
  pids+=($!)
  i=$((i + 1))
done
wait
