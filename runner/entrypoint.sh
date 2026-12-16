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
  for _ in $(seq 60); do docker info >/dev/null 2>&1 && break; sleep 1; done
  docker info >/dev/null 2>&1 || { echo "dockerd did not start:" >&2; tail -n 30 /var/log/dockerd.log >&2; exit 1; }
  docker ps -aq | xargs -r docker rm -f >/dev/null
  docker network prune -f >/dev/null
  docker volume prune -af >/dev/null
fi
export HOME=/home/runner
exec setpriv --reuid=runner --regid=runner --init-groups ./run.sh --jitconfig "$cfg"
