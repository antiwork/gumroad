#!/bin/bash

set -e

cd /app

# exec so SIGTERM from Nomad reaches the worker and starts its graceful shutdown.
exec bundle exec bin/temporal-worker
