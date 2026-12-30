#!/bin/bash

set -e

cd $APP_DIR

consul_put() {
  curl \
    --silent \
    --request PUT \
    --data $2 \
    http://localhost:8500/v1/kv/$1 > /dev/null
}

# Set default value for port
export PORT=3000

# For preview apps, use the Nomad-allocated port and register the app's address in consul for routing
if [[ $BRANCH_DEPLOYMENT == "true" ]]; then
  if [[ ! -z "$NOMAD_HOST_PORT_puma" ]]; then
    export PORT=$NOMAD_HOST_PORT_puma
    consul_put $CUSTOM_DOMAIN $NOMAD_ADDR_puma
  fi
fi

# Production/staging images already ran this in compile_assets.sh (docker commit).
# Re-running on every boot delays Puma. The ALB health check needs an answer from Puma,
# so a new instance gets no traffic until then.
if [[ ! -f app/javascript/utils/routes.js || ! -f public/pages-tailwind.css ]]; then
  echo "npm run setup"
  npm run setup
else
  echo "npm run setup skipped (outputs already in image)"
fi

# Boot through config/puma.rb so workers, threads and the bind come from one place.
# `rails server -p` installs a user-level bind that outranks the file's `bind`, silently
# dropping its `?backlog=4096` back to Puma's 1024 default.
# Puma writes the file's `pidfile` after preloading and does not create its directory.
mkdir -p tmp/pids
exec bundle exec puma -C config/puma.rb
