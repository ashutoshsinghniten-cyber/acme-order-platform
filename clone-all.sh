#!/usr/bin/env bash
# Clone all three service repos into this folder so docker-compose can build them.
set -e
ORG=Saanvitechs
for svc in customer-service order-service notification-service; do
  if [ -d "$svc" ]; then
    echo "skip $svc (already present)"
  else
    git clone "git@github.com:$ORG/$svc.git"
  fi
done
echo "All services cloned. Now run: docker compose up --build"
