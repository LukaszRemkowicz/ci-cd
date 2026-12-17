#!/usr/bin/env bash
# One job per container: the JIT config is single-use.
# Starts as root. With DIND=1 it first runs this container's own Docker daemon (images
# survive in /var/lib/docker, a volume; leftovers of earlier jobs are removed).
# It then drops to `runner`.
set -euo pipefail
cfg="${RUNNER_JITCONFIG:?RUNNER_JITCONFIG is not set}"
unset RUNNER_JITCONFIG
stop_dockerd() {
  kill -TERM "$dockerd" 2>/dev/null || true
  for _ in $(seq 20); do kill -0 "$dockerd" 2>/dev/null || break; sleep 1; done
}
if [[ "${DIND:-}" == 1 ]]; then
  # cgroup v2: dockerd needs the container's root cgroup free of processes to hand out
  # controllers. Move every process into a child group, then enable all controllers.
  if [[ -e /sys/fs/cgroup/cgroup.controllers ]]; then
    mkdir -p /sys/fs/cgroup/init
    while read -r pid; do echo "$pid" > /sys/fs/cgroup/init/cgroup.procs 2>/dev/null || true; done \
      < /sys/fs/cgroup/cgroup.procs
    read -ra controllers < /sys/fs/cgroup/cgroup.controllers
    for c in "${controllers[@]}"; do
      echo "+$c" > /sys/fs/cgroup/cgroup.subtree_control 2>/dev/null || true
    done
  fi
  dockerd >/var/log/dockerd.log 2>&1 &
  dockerd=$!
  trap 'stop_dockerd; exit 143' TERM INT
  for _ in $(seq 60); do docker info >/dev/null 2>&1 && break; sleep 1; done
  docker info >/dev/null 2>&1 || { echo "dockerd did not start:" >&2; tail -n 30 /var/log/dockerd.log >&2; stop_dockerd; exit 1; }
  docker ps -aq | xargs -r docker rm -f >/dev/null
  docker network prune -f >/dev/null
  docker volume prune -af >/dev/null
  docker image prune -af --filter until=720h >/dev/null
  docker builder prune -af --filter until=720h >/dev/null
fi
export HOME=/home/runner
if [[ "${DIND:-}" != 1 ]]; then
  exec setpriv --reuid=runner --regid=runner --init-groups ./run.sh --jitconfig "$cfg"
fi
# DIND: stay as parent so dockerd can close its image store cleanly after the runner ends.
# set -m: a background child of a non-interactive shell would start with SIGINT ignored.
set -m
setpriv --reuid=runner --regid=runner --init-groups ./run.sh --jitconfig "$cfg" &
runner=$!
trap 'kill -TERM "$runner" 2>/dev/null || true' TERM INT
rc=0
wait "$runner" || rc=$?
while kill -0 "$runner" 2>/dev/null; do wait "$runner" || rc=$?; done  # a trapped signal ends the first wait early
stop_dockerd
exit "$rc"
