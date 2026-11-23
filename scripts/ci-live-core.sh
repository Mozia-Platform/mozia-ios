#!/usr/bin/env bash
# A disposable Mozia Core for the live suite (Tests/MoziaLiveTests) on the CircleCI macOS job.
# macOS executors cannot run Docker, so the toolchain comes from Homebrew bottles: PHP 8.4
# (with pdo_pgsql) and PostgreSQL 16, plus a checksum-verified Composer. Everything lives and
# dies with the job; it never points at a real deployment.
#
#   ci-live-core.sh setup                  clone Core, install the toolchain, migrate (run as a
#                                          background step; writes $LIVE_STATE/core-ready or
#                                          $LIVE_STATE/core-failed)
#   ci-live-core.sh wait                   wait for setup to finish
#   ci-live-core.sh start realtime|unavailable
#                                          (re)start Core and Reverb: with BROADCAST_CONNECTION=reverb
#                                          and a realtime worker on $LIVE_HTTP_PORT, or with
#                                          BROADCAST_CONNECTION=null on $LIVE_HTTP_PORT_NULL
#   ci-live-core.sh env realtime|unavailable
#                                          print the MOZIA_LIVE_* settings for that mode
#   ci-live-core.sh stop                   stop this script's Core, Reverb and worker
#   ci-live-core.sh logs                   copy server logs (secrets redacted) to $LIVE_DIR/logs
#
# Needs CORE_DIR, CORE_SHA, LIVE_DIR and LIVE_STATE. `setup` needs MOZIA_CORE_DEPLOY_KEY_B64
# from the restricted context `mozia-core-read`: a read-only deploy key for
# Mozia-Platform/mozia-core. The key is never printed and is deleted right after the clone.
# Never run this with `set -x`.
set -euo pipefail

: "${CORE_DIR:?}" "${CORE_SHA:?}" "${LIVE_DIR:?}" "${LIVE_STATE:?}"
LIVE_HTTP_PORT=${LIVE_HTTP_PORT:-8133}
LIVE_HTTP_PORT_NULL=${LIVE_HTTP_PORT_NULL:-8134}
LIVE_WS_PORT=${LIVE_WS_PORT:-18092}
LIVE_PG_PORT=${LIVE_PG_PORT:-55432}
PGDATA_DIR=${PGDATA_DIR:-$HOME/mozia-ci-pg16}
COMPOSER_VERSION=2.11.2
COMPOSER_SHA256=dd158c0afd41d15fac89e1b4e47b5d42911fe316c3687cd5edac98319b25d028

export HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_INSTALL_CLEANUP=1 \
  HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 COMPOSER_NO_INTERACTION=1
mkdir -p "$LIVE_DIR" "$LIVE_STATE"
# Absolute paths: several phases cd into CORE_DIR.
LIVE_DIR=$(cd "$LIVE_DIR" && pwd)
LIVE_STATE=$(cd "$LIVE_STATE" && pwd)

toolchain_path() {
  local prefix
  prefix=$(brew --prefix)
  export PATH="$prefix/opt/php@8.4/bin:$prefix/opt/postgresql@16/bin:$PATH"
}

# Runs a phase and records its wall time, so the cost of the Homebrew route is on record.
phase() {
  local name=$1 start=$SECONDS
  shift
  echo "==> $name"
  "$@"
  echo "$name: $((SECONDS - start)) s" | tee -a "$LIVE_DIR/timings.txt"
}

clone_core() {
  if [ -z "${MOZIA_CORE_DEPLOY_KEY_B64:-}" ]; then
    echo "MOZIA_CORE_DEPLOY_KEY_B64 is not available: attach the restricted context 'mozia-core-read'."
    return 1
  fi
  install -d -m 700 ~/.ssh
  printf '%s' "$MOZIA_CORE_DEPLOY_KEY_B64" | base64 -d > ~/.ssh/mozia_core_ro
  chmod 600 ~/.ssh/mozia_core_ro
  # GitHub's published ed25519 host key (docs.github.com "GitHub's SSH key fingerprints")
  echo 'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl' >> ~/.ssh/known_hosts
  GIT_SSH_COMMAND='ssh -i ~/.ssh/mozia_core_ro -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes' \
    git clone --quiet --no-tags git@github.com:Mozia-Platform/mozia-core.git "$CORE_DIR"
  git -C "$CORE_DIR" checkout --quiet "$CORE_SHA"
  rm -f ~/.ssh/mozia_core_ro
  test "$(git -C "$CORE_DIR" rev-parse HEAD)" = "$CORE_SHA"
  echo "mozia-core at $(git -C "$CORE_DIR" rev-parse HEAD)"
}

brew_install() {
  brew --version | head -n 1
  brew update --quiet
  HOMEBREW_NO_AUTO_UPDATE=1 brew install --quiet php@8.4 postgresql@16
}

check_php() {
  toolchain_path
  php --version | head -n 1
  local missing
  missing=$(php -r 'foreach (["pdo_pgsql","pgsql","mbstring","intl","bcmath","curl","zip","xml","sodium","pcntl"] as $e) if (!extension_loaded($e)) echo "$e ";')
  if [ -n "$missing" ]; then echo "PHP is missing extensions: $missing"; return 1; fi
  echo "PHP extensions ok"
}

composer_install() {
  toolchain_path
  curl -fsSLo "$HOME/composer.phar" "https://getcomposer.org/download/$COMPOSER_VERSION/composer.phar"
  echo "$COMPOSER_SHA256  $HOME/composer.phar" | shasum -a 256 -c -
  (cd "$CORE_DIR" && php "$HOME/composer.phar" install --no-interaction --prefer-dist --no-progress)
}

postgres_start() {
  toolchain_path
  postgres --version
  rm -rf "$PGDATA_DIR"
  initdb -D "$PGDATA_DIR" -U mozq --auth=trust -E UTF8 --locale=C > "$LIVE_DIR/initdb.log"
  pg_ctl -D "$PGDATA_DIR" -l "$LIVE_DIR/postgres.log" -w \
    -o "-p $LIVE_PG_PORT -c listen_addresses=127.0.0.1 -k /tmp" start
  createdb -h 127.0.0.1 -p "$LIVE_PG_PORT" -U mozq mozq_sdk
}

# Replaces (or adds) KEY=VALUE in Core's .env.
set_env() {
  local file=$CORE_DIR/.env
  grep -v "^$1=" "$file" > "$file.tmp" || true
  echo "$1=$2" >> "$file.tmp"
  mv "$file.tmp" "$file"
}

core_env() {
  toolchain_path
  cd "$CORE_DIR"
  cp .env.example .env
  php artisan key:generate --no-interaction > /dev/null
  set_env APP_ENV local
  set_env APP_DEBUG false
  set_env DB_CONNECTION pgsql
  set_env DB_HOST 127.0.0.1
  set_env DB_PORT "$LIVE_PG_PORT"
  set_env DB_DATABASE mozq_sdk
  set_env DB_USERNAME mozq
  set_env DB_PASSWORD ci-disposable
  set_env CACHE_STORE file
  set_env SESSION_DRIVER file
  set_env QUEUE_CONNECTION database
  # Throwaway instance only: the suite registers a dashboard developer.
  set_env MOZIA_REGISTRATION_ENABLED true
  set_env MOZIA_REGISTRATION_PER_MINUTE 100
  set_env REVERB_APP_ID mozq
  set_env REVERB_APP_KEY mozqkey
  set_env REVERB_APP_SECRET "$(php -r 'echo bin2hex(random_bytes(24));')"
  set_env REVERB_HOST 127.0.0.1
  set_env REVERB_PORT "$LIVE_WS_PORT"
  set_env REVERB_SCHEME http
  set_env REVERB_SERVER_HOST 127.0.0.1
  set_env REVERB_SERVER_PORT "$LIVE_WS_PORT"
  set_env REVERB_SCALING_ENABLED false
  php artisan migrate --force --no-interaction
}

setup() {
  rm -f "$LIVE_STATE/core-ready" "$LIVE_STATE/core-failed"
  trap 'status=$?; rm -f ~/.ssh/mozia_core_ro; [ $status -eq 0 ] || echo "$status" > "$LIVE_STATE/core-failed"' EXIT
  local start=$SECONDS
  phase "clone Core $CORE_SHA (deploy key)" clone_core
  phase "brew update + install php@8.4 postgresql@16" brew_install
  phase "PHP version and extensions" check_php
  phase "Composer $COMPOSER_VERSION + composer install" composer_install
  phase "PostgreSQL 16 (initdb + start)" postgres_start
  phase "Core .env + migrate" core_env
  echo "setup total: $((SECONDS - start)) s" | tee -a "$LIVE_DIR/timings.txt"
  touch "$LIVE_STATE/core-ready"
}

wait_ready() {
  local start=$SECONDS
  for _ in $(seq 1 1200); do
    if [ -f "$LIVE_STATE/core-ready" ]; then
      echo "Core setup finished; waited $((SECONDS - start)) s" | tee -a "$LIVE_DIR/timings.txt"
      return 0
    fi
    if [ -f "$LIVE_STATE/core-failed" ]; then
      echo "Core setup FAILED (exit $(cat "$LIVE_STATE/core-failed")); last lines of its log:"
      tail -n 80 "$LIVE_DIR/core-setup.log" 2>/dev/null || true
      return 1
    fi
    sleep 1
  done
  echo "Core setup did not finish in 20 minutes"
  tail -n 80 "$LIVE_DIR/core-setup.log" 2>/dev/null || true
  return 1
}

# Stops only this script's processes: the pids it recorded, the php -S workers serving this
# CORE_DIR and the Reverb on this port (the reconnect test restarts Reverb outside this script).
stop_core() {
  local f pid
  for f in "$LIVE_STATE"/*.pid; do
    [ -f "$f" ] || continue
    pid=$(cat "$f")
    case "$pid" in ''|0|1|*[!0-9]*) ;; *) kill "$pid" 2>/dev/null || true ;; esac
    rm -f "$f"
  done
  # `artisan serve` forks `php -S 127.0.0.1:PORT .../laravel/framework/.../server.php` workers.
  pkill -f "php -S 127.0.0.1:[0-9]+ $CORE_DIR/vendor/laravel/framework/.*server[.]php" 2>/dev/null || true
  pkill -f "artisan reverb:start --host=127.0.0.1 --port=$LIVE_WS_PORT" 2>/dev/null || true
  sleep 1
}

port_open() {
  php -r "exit(@fsockopen('127.0.0.1', $1) ? 0 : 1);"
}

start_core() {
  local mode=${1:?realtime|unavailable} port
  toolchain_path
  stop_core
  cd "$CORE_DIR"
  if [ "$mode" = realtime ]; then
    port=$LIVE_HTTP_PORT
    set_env BROADCAST_CONNECTION reverb
  else
    port=$LIVE_HTTP_PORT_NULL
    set_env BROADCAST_CONNECTION null
  fi
  set_env APP_URL "http://127.0.0.1:$port"
  php artisan config:clear > /dev/null
  PHP_CLI_SERVER_WORKERS=4 nohup php artisan serve --host=127.0.0.1 --port="$port" --no-reload \
    >> "$LIVE_DIR/serve-$mode.log" 2>&1 &
  echo $! > "$LIVE_STATE/serve.pid"
  # Reverb runs in both modes. The SDK opens the socket before it asks Core to subscribe, so
  # the 503 case needs a reachable Reverb and a Core whose broadcaster is null.
  nohup php artisan reverb:start --host=127.0.0.1 --port="$LIVE_WS_PORT" >> "$LIVE_DIR/reverb.log" 2>&1 &
  echo $! > "$LIVE_STATE/reverb.pid"
  if [ "$mode" = realtime ]; then
    nohup php artisan queue:work database --queue=realtime,default --sleep=1 --tries=1 \
      >> "$LIVE_DIR/worker.log" 2>&1 &
    echo $! > "$LIVE_STATE/worker.pid"
  fi
  for _ in $(seq 1 60); do
    if curl -fs -o /dev/null "http://127.0.0.1:$port/up" && port_open "$LIVE_WS_PORT"; then
      echo "Core ($mode, BROADCAST_CONNECTION=$([ "$mode" = realtime ] && echo reverb || echo null)) is up on http://127.0.0.1:$port, Reverb on $LIVE_WS_PORT"
      return 0
    fi
    sleep 1
  done
  echo "Core ($mode) did not come up"
  tail -n 40 "$LIVE_DIR/serve-$mode.log" 2>/dev/null || true
  return 1
}

live_env() {
  local mode=${1:?realtime|unavailable}
  # The client needs Reverb settings in both modes: without them the SDK refuses locally with
  # REALTIME_NOT_CONFIGURED and never asks the server, which then cannot answer 503.
  if [ "$mode" = realtime ]; then
    echo "MOZIA_LIVE_URL=http://127.0.0.1:$LIVE_HTTP_PORT"
  else
    echo "MOZIA_LIVE_URL=http://127.0.0.1:$LIVE_HTTP_PORT_NULL"
    echo "MOZIA_LIVE_EXPECT_REALTIME_UNAVAILABLE=1"
  fi
  echo "MOZIA_LIVE_REVERB_KEY=mozqkey"
  echo "MOZIA_LIVE_REVERB_PORT=$LIVE_WS_PORT"
}

copy_logs() {
  mkdir -p "$LIVE_DIR/logs"
  tail -n 300 "$CORE_DIR/storage/logs/laravel.log" 2>/dev/null \
    | sed -E 's/(APP_KEY|_SECRET|_TOKEN|PASSWORD|raw_key|session_token)([=:"'"'"' ]+)[^[:space:]"'"'"',}]+/\1\2***/g' \
    > "$LIVE_DIR/logs/laravel-tail.txt" || true
}

case "${1:-}" in
  setup) setup ;;
  wait) wait_ready ;;
  start) start_core "${2:-}" ;;
  stop) stop_core ;;
  env) live_env "${2:-}" ;;
  logs) copy_logs ;;
  *) sed -n '2,23p' "$0"; exit 2 ;;
esac
