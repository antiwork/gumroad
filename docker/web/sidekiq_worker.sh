#!/bin/bash

set -e

consul_put() {
  curl \
    --silent \
    --request PUT \
    --data $2 \
    http://docker-host.intranet:8500/v1/kv/$1 > /dev/null
}

cd /app

# exec so the stop signal from Nomad reaches Sidekiq. Without it bash keeps the signal, and Nomad
# kills Sidekiq in the middle of its jobs, which leaves their unique locks behind.
if [ "$1" = "long" ]; then
  exec bundle exec sidekiq \
    -q long
else
  # `exports` is listed last: with strict queue order a big sales export only uses threads that
  # critical/default/low leave free, so it can't starve other `low` jobs.
  # Preview apps run no `long` worker, so this one takes `long` too, after everything else.
  # Checkout queues PDF stamping there, and without it a buyer's stamped download never arrives.
  long_queue=()
  if [[ $BRANCH_DEPLOYMENT == "true" ]]; then
    long_queue=(-q long)
  fi
  exec bundle exec sidekiq \
    -q critical \
    -q default \
    -q low \
    -q exports \
    "${long_queue[@]}"
fi
