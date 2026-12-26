#!/usr/bin/env bash
#
# MailWizz Email Marketing Application - installer for Ubuntu 24.04
# Bare-metal: Nginx + PHP-FPM + MariaDB (no Docker / containers)
#
# Usage:
#   sudo ./install-mailwizz.sh --version 3.0.8 --port 8080
#   sudo ./install-mailwizz.sh -v 3.0.8 -p 8080
#
# Options (only these two):
#   -v, --version   MailWizz version   (default: 3.0.8)
#   -p, --port      Web port to serve the installer/app on (default: 8080)
#
# MailWizz is a paid CodeCanyon product, so the zip cannot be downloaded
# automatically. Download it from your CodeCanyon "Downloads" page
# (codecanyon-zZEBMvrz-mailwizz-email-marketing-application) and place the
# zip in the same folder as this script, in /root, or in /tmp, e.g.
#   codecanyon-zZEBMvrz-mailwizz-email-marketing-application.zip
#
# Re-runnable: DB credentials are generated once and reused on every run.

set -euo pipefail

VERSION="3.0.8"
PORT="8080"

while [[ $# -gt 0 ]]; do
  case "$1" in
    -v|--version) VERSION="${2:?missing version}"; shift 2 ;;
    -p|--port)    PORT="${2:?missing port}"; shift 2 ;;
    -h|--help)    sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1 (use --version and --port)"; exit 1 ;;
  esac
done

[[ $EUID -eq 0 ]] || { echo "Run as root (sudo)."; exit 1; }
[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT >= 1 && PORT <= 65535 )) || { echo "Invalid port: $PORT"; exit 1; }

APP_DIR="/var/www/mailwizz"
CRED_FILE="/root/.mailwizz-credentials"
DB_NAME="mailwizz"
DB_USER="mailwizz"
SITE_CONF="/etc/nginx/sites-available/mailwizz.conf"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export DEBIAN_FRONTEND=noninteractive

log() { echo -e "\n\033[1;32m==> $*\033[0m"; }

# ---------------------------------------------------------------- port check
if ss -ltn "( sport = :$PORT )" | grep -q LISTEN; then
  # allowed only if it is our own nginx site already on that port
  if ! grep -qs "listen $PORT;" "$SITE_CONF" 2>/dev/null; then
    echo "Port $PORT is already in use by another service. Choose a different --port."
    exit 1
  fi
fi

# --------------------------------------------------------------- locate zip
log "Locating MailWizz $VERSION zip"
ZIP=""
for dir in "$SCRIPT_DIR" /root /tmp "$PWD"; do
  for f in "$dir"/codecanyon-zZEBMvrz-mailwizz-email-marketing-application*.zip \
           "$dir"/mailwizz*"$VERSION"*.zip "$dir"/mailwizz*.zip; do
    [[ -f "$f" ]] && { ZIP="$f"; break 2; }
  done
done
[[ -n "$ZIP" ]] || { echo "MailWizz zip not found. Put the CodeCanyon zip next to this script and re-run."; exit 1; }
echo "Using: $ZIP"

# ----------------------------------------------------------------- packages
log "Installing packages"
apt-get update -y
apt-get install -y nginx mariadb-server unzip curl openssl cron ufw rsync \
  php-fpm php-cli php-mysql php-mbstring php-curl php-gd php-imap php-intl \
  php-zip php-xml php-soap php-bcmath php-opcache

PHP_VER="$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')"
PHP_SOCK="/run/php/php${PHP_VER}-fpm.sock"
systemctl enable --now mariadb nginx "php${PHP_VER}-fpm" cron

# ---------------------------------------------------------------------- PHP
log "Tuning PHP"
cat > "/etc/php/${PHP_VER}/fpm/conf.d/99-mailwizz.ini" <<EOF
memory_limit = 256M
max_execution_time = 300
upload_max_filesize = 64M
post_max_size = 64M
EOF
systemctl restart "php${PHP_VER}-fpm"

# ----------------------------------------------------------------- database
log "Configuring database"
if [[ -f "$CRED_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$CRED_FILE"
else
  DB_PASS="$(openssl rand -hex 16)"
  umask 077
  cat > "$CRED_FILE" <<EOF
DB_NAME='$DB_NAME'
DB_USER='$DB_USER'
DB_PASS='$DB_PASS'
EOF
  chmod 600 "$CRED_FILE"
fi

mysql <<SQL
CREATE DATABASE IF NOT EXISTS \`$DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '$DB_USER'@'localhost' IDENTIFIED BY '$DB_PASS';
ALTER USER '$DB_USER'@'localhost' IDENTIFIED BY '$DB_PASS';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO '$DB_USER'@'localhost';
FLUSH PRIVILEGES;
SQL

# ------------------------------------------------------------------ app code
log "Extracting MailWizz"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
unzip -q "$ZIP" -d "$TMP"

# The CodeCanyon zip holds mailwizz-X/latest (full app, has install/) and
# mailwizz-X/update (upgrade only, no installer). Use the folder with install/index.php.
INSTALLER="$(find "$TMP" -maxdepth 5 -path '*/install/index.php' -not -path '*/update/*' -print -quit)"
if [[ -n "$INSTALLER" ]]; then
  SRC="$(dirname "$(dirname "$INSTALLER")")"
elif [[ -d "$APP_DIR/apps" ]]; then
  # existing install: fall back to the update package
  SRC="$(find "$TMP" -maxdepth 4 -type d -name update -print -quit)"
else
  echo "Could not find the full MailWizz app (latest/install) inside the zip."; exit 1
fi
[[ -d "$SRC/apps" ]] || { echo "Unexpected zip layout: no apps/ in $SRC"; exit 1; }
echo "Using app source: ${SRC#"$TMP"/}"

if [[ -d "$APP_DIR/apps" ]]; then
  echo "Existing install found - updating files, keeping your config and uploads."
  rsync -a --exclude 'apps/common/config/main-custom.php' \
           --exclude 'apps/common/config/main-*.php' \
           --exclude 'frontend/assets/files' --exclude 'customer/assets/files' \
           --exclude 'install' "$SRC"/ "$APP_DIR"/ 2>/dev/null \
    || cp -a "$SRC"/. "$APP_DIR"/
else
  mkdir -p "$APP_DIR"
  cp -a "$SRC"/. "$APP_DIR"/
fi

# the zip may omit empty writable folders - create them
for p in apps/common/runtime apps/common/runtime/cache apps/common/config \
         frontend/assets/cache frontend/assets/files backend/assets/cache \
         customer/assets/cache customer/assets/files; do
  mkdir -p "$APP_DIR/$p"
done

chown -R www-data:www-data "$APP_DIR"
find "$APP_DIR" -type d -exec chmod 755 {} \;
find "$APP_DIR" -type f -exec chmod 644 {} \;
for p in apps/common/runtime apps/common/config frontend/assets backend/assets customer/assets; do
  chmod -R 775 "$APP_DIR/$p"
done

# -------------------------------------------------------------------- nginx
log "Configuring Nginx on port $PORT"
cat > "$SITE_CONF" <<EOF
server {
    listen $PORT;
    listen [::]:$PORT;
    server_name _;
    root $APP_DIR;
    index index.php;
    client_max_body_size 64M;

    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }
    location /backend {
        try_files \$uri \$uri/ /backend/index.php?\$query_string;
    }
    location /customer {
        try_files \$uri \$uri/ /customer/index.php?\$query_string;
    }
    location /api {
        try_files \$uri \$uri/ /api/index.php?\$query_string;
    }
    location /install {
        try_files \$uri \$uri/ /install/index.php?\$query_string;
    }

    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:$PHP_SOCK;
        fastcgi_read_timeout 300;
    }

    # never serve internal app code or dotfiles directly
    location ~ ^/apps/ { deny all; }
    location ~ /\.(?!well-known) { deny all; }
}
EOF
ln -sf "$SITE_CONF" /etc/nginx/sites-enabled/mailwizz.conf
nginx -t
systemctl reload nginx

# ----------------------------------------------------------------- firewall
if ufw status | grep -q "Status: active"; then
  ufw allow "$PORT"/tcp >/dev/null
fi

# --------------------------------------------------------------------- cron
log "Installing MailWizz cron job"
CRON_LINE="* * * * * /usr/bin/php -q $APP_DIR/apps/console/console.php cron >/dev/null 2>&1"
( crontab -u www-data -l 2>/dev/null | grep -v 'apps/console/console.php' || true; echo "$CRON_LINE" ) \
  | crontab -u www-data -

# ------------------------------------------------------------------- summary
IP="$(hostname -I | awk '{print $1}')"
cat <<EOF

=====================================================================
 MailWizz $VERSION is ready for the web installer.

 Open:   http://$IP:$PORT/install/

 Database details to enter in the installer:
   Host:      localhost
   Database:  $DB_NAME
   Username:  $DB_USER
   Password:  $DB_PASS
 (saved in $CRED_FILE)

 After the web install finishes:
   rm -rf $APP_DIR/install
 Then log in at:  http://$IP:$PORT/backend/
 The cron job (every minute, as www-data) is already installed.
=====================================================================
EOF
