#!/usr/bin/env bash
# One job per container: the JIT config is single-use.
# Starts as root. With DIND=1 it first runs this container's own Docker daemon (images
# survive in /var/lib/docker, a volume; leftovers of earlier jobs are removed).
# It then drops to `runner`.
set -euo pipefail
cfg="${RUNNER_JITCONFIG:?RUNNER_JITCONFIG is not set}"
unset RUNNER_JITCONFIG
if [[ "${DIND:-}" == 1 ]]; then
  dockerd >/var/log/dockerd.log 2>&1 &
  dockerd=$!
  for _ in $(seq 60); do docker info >/dev/null 2>&1 && break; sleep 1; done
  docker info >/dev/null 2>&1 || { echo "dockerd did not start:" >&2; tail -n 30 /var/log/dockerd.log >&2; exit 1; }
  docker ps -aq | xargs -r docker rm -f >/dev/null
  docker network prune -f >/dev/null
  docker volume prune -af >/dev/null
fi
export HOME=/home/runner
if [[ "${DIND:-}" != 1 ]]; then
  exec setpriv --reuid=runner --regid=runner --init-groups ./run.sh --jitconfig "$cfg"
fi
# DIND: stay as parent so dockerd can close its image store cleanly after the runner ends.
setpriv --reuid=runner --regid=runner --init-groups ./run.sh --jitconfig "$cfg" &
runner=$!
trap 'kill -TERM "$runner" 2>/dev/null || true' TERM INT
rc=0
wait "$runner" || rc=$?
while kill -0 "$runner" 2>/dev/null; do wait "$runner" || rc=$?; done  # a trapped signal ends the first wait early
kill -TERM "$dockerd" 2>/dev/null || true
for _ in $(seq 20); do kill -0 "$dockerd" 2>/dev/null || break; sleep 1; done
exit "$rc"
