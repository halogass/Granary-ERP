#!/bin/sh
# Granary installer: sets up the prebuilt Docker images of the latest release, with no git clone and no build.
#
#   curl -fsSL https://raw.githubusercontent.com/halogass/Granary-ERP/main/install.sh | sh
#
# It creates ./granary with the release's docker-compose.yml, its config files and a .env with a fresh random value
# for every secret, asks two questions (local trial or your domain; the admin's email), then starts the stack.
#
# Without a terminal, or to skip the questions, set them first:
#   GRANARY_MODE=local|domain   GRANARY_DOMAIN=erp.example.com   GRANARY_ADMIN_EMAIL=you@example.com
#   GRANARY_ADMIN_NAME="Your Name"   GRANARY_DIR=./granary   GRANARY_VERSION=1.0.3 (default: the latest release)
#   GRANARY_REGISTRY=docker.io/granaryerp (default: ghcr.io/halogass)   GRANARY_NO_START=1 (write files, don't start)
set -eu

REPO="halogass/Granary-ERP"
RAW="https://raw.githubusercontent.com/$REPO"
DIR="${GRANARY_DIR:-./granary}"

say() { printf '%s\n' "$*"; }
die() { printf 'granary install: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# ─── What we need ──────────────────────────────────────────────────────────────
have docker || die "Docker is not installed. Install Docker Engine first: https://docs.docker.com/engine/install/"
docker compose version >/dev/null 2>&1 || die "the Docker Compose plugin is missing (docker compose). See https://docs.docker.com/compose/install/"
docker info >/dev/null 2>&1 || die "cannot reach Docker. Is it running, and may this user use it? (try: sudo usermod -aG docker \$USER, then log in again)"
if have curl; then fetch() { curl -fsSL "$1" -o "$2"; }
elif have wget; then fetch() { wget -qO "$2" "$1"; }
else die "curl or wget is needed"; fi

secret() {
  if have openssl; then openssl rand -hex "${1:-32}"
  else od -An -tx1 -N"${1:-32}" /dev/urandom | tr -d ' \n'; fi
}

# Questions go to the terminal even when this script arrives through a pipe.
TTY=""
if [ -r /dev/tty ] && (exec </dev/tty) 2>/dev/null; then TTY=/dev/tty; fi
ask() { # ask VAR "question" "default"
  eval "cur=\${$1:-}"
  if [ -z "$cur" ] && [ -n "$TTY" ]; then
    printf '%s [%s]: ' "$2" "$3" >/dev/tty
    read -r cur </dev/tty || cur=""
  fi
  [ -n "$cur" ] || cur="$3"
  eval "$1=\$cur"
}

[ ! -e "$DIR/.env" ] || die "$DIR/.env already exists. To upgrade: cd $DIR, set GRANARY_VERSION in .env, then docker compose pull && docker compose up -d"

# ─── Which release ────────────────────────────────────────────────────────────
VERSION="${GRANARY_VERSION:-}"
if [ -z "$VERSION" ]; then
  tmp=$(mktemp)
  fetch "https://api.github.com/repos/$REPO/releases/latest" "$tmp" || die "could not look up the latest release"
  VERSION=$(sed -n 's/.*"tag_name": *"v\{0,1\}\([^"]*\)".*/\1/p' "$tmp" | head -n 1)
  rm -f "$tmp"
  [ -n "$VERSION" ] || die "could not read the latest release; set GRANARY_VERSION"
fi
VERSION=${VERSION#v}
say "Installing Granary $VERSION into $DIR"

# ─── The release's files ──────────────────────────────────────────────────────
mkdir -p "$DIR/infra/searxng" "$DIR/infra/coturn" "$DIR/infra/nginx"
for f in docker-compose.yml .env.example infra/searxng/settings.yml infra/coturn/turnserver.conf infra/nginx/granary.conf; do
  fetch "$RAW/v$VERSION/$f" "$DIR/$f" || die "could not download $f for v$VERSION"
done
cd "$DIR"

# ─── Questions ────────────────────────────────────────────────────────────────
ask GRANARY_MODE "Run it as a local trial (local) or on your domain (domain)?" "local"
case "$GRANARY_MODE" in
  local|domain) ;;
  *) die "GRANARY_MODE must be local or domain" ;;
esac
if [ "$GRANARY_MODE" = domain ]; then
  ask GRANARY_DOMAIN "Domain (DNS already pointing at this server), e.g. erp.example.com" ""
  GRANARY_DOMAIN=$(printf '%s' "$GRANARY_DOMAIN" | sed 's#^https\{0,1\}://##; s#/.*$##')
  [ -n "$GRANARY_DOMAIN" ] || die "a domain is needed for GRANARY_MODE=domain"
fi
ask GRANARY_ADMIN_EMAIL "Admin email (your first sign-in)" "admin@example.com"
ask GRANARY_ADMIN_NAME "Admin name" "Admin"
GRANARY_ADMIN_NAME=$(printf '%s' "$GRANARY_ADMIN_NAME" | tr -d '"\\$`')

# ─── .env ─────────────────────────────────────────────────────────────────────
umask 077   # .env holds every secret: readable by this user only
cp .env.example .env
setenv() { # setenv KEY VALUE: replace the KEY= line (the whole line, comment included)
  K="$1" V="$2" awk 'BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"]; done = 0 }
    index($0, k "=") == 1 { print k "=" v; done = 1; next } { print }
    END { if (!done) print k "=" v }' .env >.env.new && mv .env.new .env
}

DB_PW=$(secret 24); REDIS_PW=$(secret 24); ADMIN_PW=$(secret 10)
setenv GRANARY_VERSION "$VERSION"
[ -z "${GRANARY_REGISTRY:-}" ] || setenv GRANARY_REGISTRY "$GRANARY_REGISTRY"
setenv APP_SECRET_KEY "$(secret 48)"
setenv POSTGRES_PASSWORD "$DB_PW"
setenv DATABASE_URL "postgresql://granary:$DB_PW@db:5432/granary"
setenv REDIS_PASSWORD "$REDIS_PW"
setenv REDIS_URL "redis://:$REDIS_PW@redis:6379/0"
setenv CELERY_BROKER_URL "redis://:$REDIS_PW@redis:6379/1"
setenv CELERY_RESULT_BACKEND "redis://:$REDIS_PW@redis:6379/2"
for k in NEXTAUTH_SECRET SIGNAL_TICKET_KEY INTERNAL_AUTH_TOKEN MINIO_SECRET_KEY WHATSAPP_SERVICE_TOKEN \
         PDF_SERVICE_TOKEN FACE_SERVICE_TOKEN RESEARCH_SERVICE_TOKEN SEARXNG_SECRET STT_SERVICE_TOKEN TURN_SECRET; do
  setenv "$k" "$(secret 32)"
done
setenv JWT_SECRET_KEY "$(secret 64)"
setenv SUPERADMIN_EMAIL "$GRANARY_ADMIN_EMAIL"
setenv SUPERADMIN_NAME "\"$GRANARY_ADMIN_NAME\""
setenv SUPERADMIN_PASSWORD "$ADMIN_PW"

if [ "$GRANARY_MODE" = local ]; then
  URL="http://localhost:3000"
  setenv APP_URL "$URL"
  setenv SIGNAL_URL "ws://localhost:3003"
  setenv CORS_ORIGINS '["http://localhost:3000"]'
  setenv MINIO_PUBLIC_URL "http://localhost:9000"
  setenv TURN_EXTERNAL_IP "127.0.0.1"
  setenv TURN_URIS '["turn:localhost:3478"]'
else
  URL="https://$GRANARY_DOMAIN"
  setenv APP_URL "$URL"
  setenv SIGNAL_URL "wss://$GRANARY_DOMAIN/ws/signal"
  setenv CORS_ORIGINS "[\"$URL\"]"
  setenv MINIO_PUBLIC_URL "$URL/minio"
  setenv TURN_EXTERNAL_IP "auto"
  setenv TURN_URIS "[\"turn:$GRANARY_DOMAIN:3478\"]"
  sed "s/server_name _;/server_name $GRANARY_DOMAIN;/" infra/nginx/granary.conf >infra/nginx/granary.conf.new \
    && mv infra/nginx/granary.conf.new infra/nginx/granary.conf
fi

chmod 600 .env

if [ -n "${GRANARY_NO_START:-}" ]; then
  say "Files written to $DIR. Start with: cd $DIR && docker compose pull && docker compose up -d --no-build"
  exit 0
fi

# ─── Start ────────────────────────────────────────────────────────────────────
say "Downloading the images (a few GB the first time)..."
docker compose pull --quiet
docker compose up -d --no-build

say "Waiting for Granary to start (the first start sets up the database, a minute or two)..."
i=0
until docker compose exec -T backend curl -fsS http://localhost:8000/health >/dev/null 2>&1; do
  i=$((i + 1))
  [ "$i" -lt 100 ] || die "the backend did not start in time. Check: cd $DIR && docker compose logs backend"
  sleep 3
done

say ""
say "Granary $VERSION is running."
if [ "$GRANARY_MODE" = local ]; then
  say "  Open:      $URL"
else
  say "  It listens on 127.0.0.1 only. Put Nginx with HTTPS in front of it (the site file is ready):"
  say "    sudo apt-get install -y nginx certbot python3-certbot-nginx"
  say "    sudo cp $(pwd)/infra/nginx/granary.conf /etc/nginx/sites-available/granary"
  say "    sudo ln -s /etc/nginx/sites-available/granary /etc/nginx/sites-enabled/granary"
  say "    sudo rm -f /etc/nginx/sites-enabled/default && sudo nginx -t && sudo systemctl reload nginx"
  say "    sudo certbot --nginx -d $GRANARY_DOMAIN"
  say "  Then open: $URL   (more: https://github.com/$REPO/blob/main/docs/DEPLOYMENT.md)"
fi
say "  Sign in:   $GRANARY_ADMIN_EMAIL"
say "  Password:  $ADMIN_PW   (change it after the first sign-in)"
say "  Files:     $(pwd)   (keep .env safe: it holds every secret)"
say "  Next:      Settings > Nary & AI to connect your AI model."
