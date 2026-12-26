#!/usr/bin/env bash
# =============================================================================
# mailstack.sh - Postfix (INBOUND ONLY, port 25) + KumoMTA (OUTBOUND, port 2525)
# Ubuntu 22.04 / 24.04
#
# Menu:
#   1) Fresh install
#   2) Add domain
#   3) Add email address (inbound mailbox)
#   4) Disable an email address (inbound + outbound)
#   5) Disable ALL email (kill switch)
#   6) Re-enable email address / re-enable ALL
#   7) Status
#   8) Reset mailbox password
#   9) List mailboxes
#  10) Remove mailbox
#  11) Rspamd status / test
#  12) Install / reconfigure Rspamd for inbound only
#  13) Install / reconfigure Roundcube + PHP 8.3 + MariaDB + Nginx
#  14) Install / reconfigure Rspamd Web UI + Nginx
#  15) Enforce Postfix outbound via KumoMTA only
#  16) Configure Rspamd rejected-message quarantine
# =============================================================================
set -Eeuo pipefail

# ----------------------------- paths -----------------------------------------
CONF=/etc/mailstack.conf
KUMO_ETC=/opt/kumomta/etc
POLICY=$KUMO_ETC/policy
DKIM_DIR=$KUMO_ETC/dkim
KILL_FILE=$POLICY/DISABLE_ALL
DISABLED_FILE=$POLICY/disabled_senders.txt

PF_VDOMAINS=/etc/postfix/virtual_domains
PF_VMAILBOX=/etc/postfix/vmailbox
VMAIL_BASE=/var/mail/vhosts
DOVECOT_USERS=/etc/dovecot/mail-users
ROUNDCUBE_CONFIG=/etc/roundcube/config.inc.php

# ----------------------------- colours / helpers -----------------------------
R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[36m'; N=$'\e[0m'
info()  { echo "${B}[*]${N} $*"; }
ok()    { echo "${G}[+]${N} $*"; }
warn()  { echo "${Y}[!]${N} $*"; }
err()   { echo "${R}[x]${N} $*" >&2; }
die()   { err "$*"; exit 1; }
trap 'err "Failed at line $LINENO. Fix the problem and re-run."' ERR

[[ $EUID -eq 0 ]] || die "Run as root:  sudo bash $0"

# ask VAR "Prompt" "default"
ask() {
  local __var=$1 __prompt=$2 __def=${3:-} __in
  if [[ -n $__def ]]; then
    read -r -p "$__prompt [$__def]: " __in || true
    __in=${__in:-$__def}
  else
    while :; do
      read -r -p "$__prompt: " __in || true
      [[ -n $__in ]] && break
      warn "A value is required."
    done
  fi
  printf -v "$__var" '%s' "$__in"
}

# confirm "Question" -> returns 0 for yes
confirm() {
  local a
  read -r -p "$1 [y/N]: " a || true
  [[ $a =~ ^[Yy]$ ]]
}

valid_domain() { [[ $1 =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]]; }
valid_email()  { [[ $1 =~ ^[a-z0-9._%+-]+@([a-z0-9-]+\.)+[a-z]{2,}$ ]]; }
valid_ipv4()   {
  [[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  local IFS=.; local -a o=($1)
  for x in "${o[@]}"; do ((x <= 255)) || return 1; done
}
valid_ip_or_cidr() { valid_ipv4 "${1%%/*}" && { [[ $1 != */* ]] || [[ ${1##*/} =~ ^[0-9]+$ && ${1##*/} -le 32 ]]; }; }

ask_domain() {
  local __var=$1 __prompt=$2 __def=${3:-} __v
  while :; do
    ask __v "$__prompt" "$__def"
    __v=${__v,,}
    valid_domain "$__v" && break
    warn "Not a valid domain (example: example.com)."
  done
  printf -v "$__var" '%s' "$__v"
}

load_conf() {
  [[ -f $CONF ]] || die "No installation found ($CONF missing). Run option 1 (Fresh install) first."
  # shellcheck disable=SC1090
  source "$CONF"
}

save_conf() {
  cat > "$CONF" <<EOF
HOSTNAME_FQDN="$HOSTNAME_FQDN"
PRIMARY_DOMAIN="$PRIMARY_DOMAIN"
SEND_IPS="$SEND_IPS"
SELECTOR="$SELECTOR"
DMARC_EMAIL="$DMARC_EMAIL"
RC_PORT="${RC_PORT:-8080}"
RSPAMD_WEB_PORT="${RSPAMD_WEB_PORT:-8081}"
EOF
  chmod 600 "$CONF"
}

need_installed() {
  load_conf
  command -v postconf >/dev/null || die "Postfix not installed."
  [[ -d $POLICY ]] || die "KumoMTA not installed."
}

# =============================================================================
# POSTFIX
# =============================================================================
install_postfix() {
  info "Installing Postfix..."
  echo "postfix postfix/mailname string $HOSTNAME_FQDN"        | debconf-set-selections
  echo "postfix postfix/main_mailer_type select Internet Site" | debconf-set-selections
  DEBIAN_FRONTEND=noninteractive apt-get install -y postfix postfix-pcre >/dev/null

  if ! id vmail >/dev/null 2>&1; then
    groupadd -g 5000 vmail
    useradd -g vmail -u 5000 -d "$VMAIL_BASE" -s /usr/sbin/nologin vmail
  fi
  mkdir -p "$VMAIL_BASE"; chown -R vmail:vmail "$VMAIL_BASE"; chmod 770 "$VMAIL_BASE"

  touch "$PF_VDOMAINS" "$PF_VMAILBOX"
  postmap "$PF_VDOMAINS"; postmap "$PF_VMAILBOX"

  info "Configuring Postfix (receive only)..."
  postconf -e "myhostname = $HOSTNAME_FQDN"
  postconf -e "mydomain = $PRIMARY_DOMAIN"
  postconf -e "myorigin = \$mydomain"
  postconf -e "inet_interfaces = all"
  postconf -e "inet_protocols = ipv4"
  postconf -e "mydestination = \$myhostname, localhost.\$mydomain, localhost"
  postconf -e "mynetworks = 127.0.0.0/8"

  # virtual (hosted) domains + mailboxes
  postconf -e "virtual_mailbox_domains = hash:$PF_VDOMAINS"
  postconf -e "virtual_mailbox_maps = hash:$PF_VMAILBOX"
  postconf -e "virtual_mailbox_base = $VMAIL_BASE"
  postconf -e "virtual_uid_maps = static:5000"
  postconf -e "virtual_gid_maps = static:5000"
  postconf -e "virtual_minimum_uid = 100"

  # never relay for anyone
  postconf -e "smtpd_relay_restrictions = reject_unauth_destination"
  postconf -e "smtpd_recipient_restrictions = reject_unauth_destination"

  # All remote/outbound mail accepted by Postfix MUST be handed to KumoMTA.
  # Postfix is never permitted to deliver directly to destination MX servers.
  # Hosted virtual mailbox recipients are still delivered locally to Maildir.
  postconf -e "relayhost = [127.0.0.1]:2525"
  postconf -e "default_transport = smtp"
  postconf -e "relay_transport = smtp"
  postconf -e "smtp_fallback_relay ="

  # Extra safety net: the Postfix SMTP client cannot connect directly to
  # destination port 25. It can connect to local KumoMTA on port 2525.
  info "Adding firewall rule that blocks the postfix user from sending on port 25..."
  echo "iptables-persistent iptables-persistent/autosave_v4 boolean true" | debconf-set-selections
  echo "iptables-persistent iptables-persistent/autosave_v6 boolean true" | debconf-set-selections
  DEBIAN_FRONTEND=noninteractive apt-get install -y iptables iptables-persistent >/dev/null
  if ! iptables -C OUTPUT -p tcp --dport 25 -m owner --uid-owner postfix -j REJECT 2>/dev/null; then
    iptables -A OUTPUT -p tcp --dport 25 -m owner --uid-owner postfix -j REJECT
  fi
  netfilter-persistent save >/dev/null 2>&1 || true

  systemctl enable postfix >/dev/null 2>&1
  postfix check
  systemctl restart postfix
  ok "Postfix receives inbound mail on port 25; all remote outbound mail is relayed to KumoMTA at 127.0.0.1:2525."
}

configure_postfix_kumo_relay() {
  need_installed
  command -v postconf >/dev/null 2>&1 || die "Postfix is not installed."
  systemctl is-active --quiet kumomta || die "KumoMTA is not running; start it before enabling Postfix relay."
  info "Enforcing Postfix-to-KumoMTA-only outbound routing..."
  postconf -e "relayhost = [127.0.0.1]:2525"
  postconf -e "default_transport = smtp"
  postconf -e "relay_transport = smtp"
  postconf -e "smtp_fallback_relay ="
  postfix check
  systemctl restart postfix
  local rh dt rt
  rh=$(postconf -h relayhost); dt=$(postconf -h default_transport); rt=$(postconf -h relay_transport)
  [[ "$rh" == "[127.0.0.1]:2525" && "$dt" == "smtp" && "$rt" == "smtp" ]] || die "Postfix relay settings did not validate."
  ok "Verified: Postfix remote delivery is routed through KumoMTA at 127.0.0.1:2525."
  ok "The existing firewall rule still blocks the Postfix user from connecting to destination port 25 directly."
}

pf_add_domain() {
  local d=$1
  if grep -qiE "^${d//./\\.}[[:space:]]" "$PF_VDOMAINS"; then
    warn "Postfix already hosts $d"
  else
    echo "$d OK" >> "$PF_VDOMAINS"
    postmap "$PF_VDOMAINS"
    ok "Postfix: now receiving mail for $d"
  fi
  systemctl reload postfix
}

pf_add_mailbox() {
  local addr=$1 user=${1%@*} dom=${1#*@}
  if grep -qiE "^${addr//./\\.}[[:space:]]" "$PF_VMAILBOX"; then
    warn "Mailbox $addr already exists."
    return
  fi
  echo "$addr $dom/$user/" >> "$PF_VMAILBOX"
  postmap "$PF_VMAILBOX"
  # Create a complete Maildir tree for Postfix delivery and Dovecot access.
  mkdir -p "$VMAIL_BASE/$dom/$user"/{cur,new,tmp}
  chown -R vmail:vmail "$VMAIL_BASE/$dom"
  chmod -R 700 "$VMAIL_BASE/$dom/$user"
  systemctl reload postfix
  ok "Inbound mailbox created: $addr  (Maildir: $VMAIL_BASE/$dom/$user/)"
  if command -v doveadm >/dev/null 2>&1; then
    dovecot_set_password "$addr"
  else
    warn "Dovecot is not installed; no mailbox password was created."
  fi
}

# =============================================================================
# DOVECOT - IMAP mailbox access and password authentication
# =============================================================================
install_dovecot() {
  info "Installing Dovecot IMAP..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y dovecot-core dovecot-imapd ssl-cert >/dev/null
  mkdir -p "$(dirname "$DOVECOT_USERS")"
  touch "$DOVECOT_USERS"
  chown root:dovecot "$DOVECOT_USERS"
  chmod 640 "$DOVECOT_USERS"

  local cert=/etc/ssl/certs/ssl-cert-snakeoil.pem
  local key=/etc/ssl/private/ssl-cert-snakeoil.key
  if [[ -r "/etc/letsencrypt/live/$HOSTNAME_FQDN/fullchain.pem" && -r "/etc/letsencrypt/live/$HOSTNAME_FQDN/privkey.pem" ]]; then
    cert="/etc/letsencrypt/live/$HOSTNAME_FQDN/fullchain.pem"
    key="/etc/letsencrypt/live/$HOSTNAME_FQDN/privkey.pem"
  else
    warn "No Let's Encrypt certificate found for $HOSTNAME_FQDN. Dovecot will use the Ubuntu snakeoil certificate; install a trusted certificate before production use."
  fi

  cat > /etc/dovecot/conf.d/99-mailstack.conf <<EOF
# Managed by mailstack.sh
protocols = imap
listen = *
mail_location = maildir:$VMAIL_BASE/%d/%n
first_valid_uid = 5000
last_valid_uid = 5000
mail_privileged_group = vmail
auth_username_format = %Lu
disable_plaintext_auth = yes
auth_mechanisms = plain login

passdb {
  driver = passwd-file
  args = username_format=%u $DOVECOT_USERS
}

userdb {
  driver = static
  args = uid=5000 gid=5000 home=$VMAIL_BASE/%d/%n
}

ssl = required
ssl_cert = <$cert
ssl_key = <$key
EOF
  # Ensure the shared mailbox tree remains accessible to the vmail account.
  chown -R vmail:vmail "$VMAIL_BASE"
  systemctl enable dovecot >/dev/null
  systemctl restart dovecot
  if systemctl is-active --quiet dovecot; then
    ok "Dovecot IMAP is running (TLS port 993)."
  else
    journalctl -u dovecot -n 30 --no-pager || true
    die "Dovecot failed to start."
  fi
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow 993/tcp >/dev/null
    ok "UFW: allowed IMAPS port 993."
  fi
}

dovecot_set_password() {
  local addr=${1,,} hash tmp
  command -v doveadm >/dev/null 2>&1 || die "Dovecot/doveadm is not installed."
  valid_email "$addr" || die "Invalid email address: $addr"
  echo
  info "Set password for $addr (input is handled by doveadm; it will not be echoed)."
  hash=$(doveadm pw -s SHA512-CRYPT) || die "Password hash generation failed."
  [[ $hash == \{SHA512-CRYPT\}* ]] || die "Unexpected password hash format."
  tmp=$(mktemp)
  if [[ -f $DOVECOT_USERS ]]; then
    awk -F: -v u="$addr" '$1 != u {print}' "$DOVECOT_USERS" > "$tmp"
  fi
  printf '%s:%s\n' "$addr" "$hash" >> "$tmp"
  install -o root -g dovecot -m 640 "$tmp" "$DOVECOT_USERS"
  rm -f "$tmp"
  ok "Mailbox password saved for $addr."
}

dovecot_list_mailboxes() {
  echo
  echo "Configured mailbox mappings:"
  if [[ -s $PF_VMAILBOX ]]; then awk '{print "  " $1}' "$PF_VMAILBOX"; else echo "  (none)"; fi
  echo
  echo "Mailboxes with Dovecot passwords:"
  if [[ -s $DOVECOT_USERS ]]; then cut -d: -f1 "$DOVECOT_USERS" | sed 's/^/  /'; else echo "  (none)"; fi
}

dovecot_reset_password_menu() {
  local addr
  ask addr "Mailbox email address"
  addr=${addr,,}
  grep -qiF "$addr " "$PF_VMAILBOX" || die "Mailbox is not configured in Postfix: $addr"
  dovecot_set_password "$addr"
}

dovecot_delete_mailbox_menu() {
  local addr dom user path
  ask addr "Mailbox email address to remove"
  addr=${addr,,}
  valid_email "$addr" || die "Invalid email address."
  grep -qiE "^${addr//./\\.}[[:space:]]" "$PF_VMAILBOX" || die "Mailbox not found: $addr"
  confirm "Remove $addr from Postfix and disable its Dovecot login? Mail files will be retained." || return
  sed -i "/^${addr//./\\.}[[:space:]]/Id" "$PF_VMAILBOX"
  postmap "$PF_VMAILBOX"
  systemctl reload postfix
  if [[ -f $DOVECOT_USERS ]]; then
    local tmp; tmp=$(mktemp)
    awk -F: -v u="$addr" '$1 != u {print}' "$DOVECOT_USERS" > "$tmp"
    install -o root -g dovecot -m 640 "$tmp" "$DOVECOT_USERS"
    rm -f "$tmp"
  fi
  ok "$addr removed from receiving and IMAP authentication. Existing mail files retained."
  dom=${addr#*@}; user=${addr%@*}; path="$VMAIL_BASE/$dom/$user"
  if confirm "Permanently delete stored messages in $path? This cannot be undone."; then
    rm -rf -- "$path"
    ok "Mailbox data deleted."
  fi
}

# =============================================================================
# RSPAMD HISTORY: use file history for WebUI; keep Redis for other modules
# =============================================================================
configure_rspamd_history_file() {
  install -d -m 0755 /etc/rspamd/local.d /etc/rspamd/override.d

  # Disable only the Redis-backed History tab module. Redis itself remains
  # enabled for Bayes, greylisting and other Rspamd stateful features.
  cat > /etc/rspamd/local.d/history_redis.conf <<'EOF'
enabled = false;
EOF
  cat > /etc/rspamd/override.d/history_redis.conf <<'EOF'
enabled = false;
EOF

  # Use Rspamd's built-in rolling history file and allow the exporter timeout
  # to complete (exporter timeout is 25s; task_timeout is set slightly higher).
  local f=/etc/rspamd/override.d/options.inc
  if [[ -f $f ]]; then
    cp -a "$f" "$f.bak.$(date +%Y%m%d%H%M%S)"
  fi
  touch "$f"
  sed -i -E '/^[[:space:]]*(history_file|history_rows|task_timeout)[[:space:]]*=/d' "$f"
  cat >> "$f" <<'EOF'
history_file = "$DBDIR/rspamd.history";
history_rows = 200;
task_timeout = 30s;
EOF
  chmod 0644 "$f"
}

# =============================================================================
# RSPAMD - inbound filtering only (Postfix smtpd milter; never KumoMTA)
# =============================================================================
install_rspamd() {
  info "Installing Rspamd and Redis for inbound spam filtering..."
  apt-get install -y lsb-release wget gpg ca-certificates redis-server >/dev/null
  install -d -m 0755 /etc/apt/keyrings
  wget -qO- https://rspamd.com/apt-stable/gpg.key \
    | gpg --dearmor --yes -o /etc/apt/keyrings/rspamd.gpg
  chmod 0644 /etc/apt/keyrings/rspamd.gpg
  local codename
  codename=$(lsb_release -cs)
  cat > /etc/apt/sources.list.d/rspamd.list <<EOF
# Official Rspamd stable repository
deb [signed-by=/etc/apt/keyrings/rspamd.gpg] http://rspamd.com/apt-stable/ $codename main
EOF
  apt-get update >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends rspamd >/dev/null

  install -d -m 0755 /etc/rspamd/local.d
  cat > /etc/rspamd/local.d/redis.conf <<'EOF'
servers = "127.0.0.1:6379";
EOF
  cat > /etc/rspamd/local.d/worker-proxy.inc <<'EOF'
# Local Postfix milter endpoint. Do not expose this port publicly.
bind_socket = "127.0.0.1:11332";
milter = yes;
timeout = 120s;
upstream "local" {
  default = yes;
  self_scan = yes;
}
EOF
  cat > /etc/rspamd/local.d/actions.conf <<'EOF'
# Conservative initial thresholds: mark likely spam; reject only high scores.
greylist = 4;
add_header = 6;
reject = 15;
EOF
  cat > /etc/rspamd/local.d/worker-controller.inc <<'EOF'
# Controller stays bound to localhost; use an SSH tunnel for the UI.
bind_socket = "127.0.0.1:11334";
EOF

  # Bind Redis to loopback only; do not expose its port to the Internet.
  if [[ -f /etc/redis/redis.conf ]]; then
    if grep -qE '^#?\s*bind ' /etc/redis/redis.conf; then
      sed -i 's/^#\?\s*bind .*/bind 127.0.0.1 ::1/' /etc/redis/redis.conf
    else
      printf '\nbind 127.0.0.1 ::1\n' >> /etc/redis/redis.conf
    fi
  fi
  systemctl enable --now redis-server

  # IMPORTANT: smtpd_milters scans SMTP sessions accepted by Postfix (inbound).
  # non_smtpd_milters is explicitly empty; KumoMTA has no Rspamd integration.
  postconf -e "smtpd_milters = inet:127.0.0.1:11332"
  postconf -e "non_smtpd_milters ="
  postconf -e "milter_protocol = 6"
  postconf -e "milter_default_action = accept"

  configure_rspamd_history_file
  rspamadm configtest || die "Rspamd configuration test failed."
  systemctl enable --now rspamd
  systemctl restart rspamd
  systemctl restart postfix
  systemctl is-active --quiet rspamd || die "Rspamd failed to start."
  systemctl is-active --quiet redis-server || die "Redis failed to start."
  ok "Rspamd enabled for inbound Postfix SMTP only; KumoMTA outbound is not filtered."
}

# =============================================================================
# RSPAMD REJECT QUARANTINE - full original message copied to a Dovecot Maildir
# =============================================================================
configure_rspamd_quarantine() {
  need_installed
  command -v rspamadm >/dev/null 2>&1 || die "Rspamd is not installed. Run option 12 first."
  command -v doveadm >/dev/null 2>&1 || die "Dovecot is not installed."
  [[ -f $PF_VDOMAINS && -f $PF_VMAILBOX && -f $DOVECOT_USERS ]] || die "Mailstack virtual mailbox/Dovecot files are missing."
  id vmail >/dev/null 2>&1 || die "The vmail account is missing."

  local qaddr qdom quser qpath existing hash tmp
  ask qaddr "Quarantine mailbox address" "spam-quarantine@$PRIMARY_DOMAIN"
  qaddr=${qaddr,,}
  valid_email "$qaddr" || die "Invalid quarantine email address: $qaddr"
  qdom=${qaddr#*@}; quser=${qaddr%@*}
  grep -qiE "^${qdom//./\\.}[[:space:]]" "$PF_VDOMAINS" || die "Domain $qdom is not hosted in Postfix. Add the domain first."
  qpath="$VMAIL_BASE/$qdom/$quser"

  # Normalize this mapping (including a literal \n suffix from the earlier helper)
  # while preserving every other virtual mailbox entry.
  existing=$(awk -v a="$qaddr" 'tolower($1)==tolower(a) {print $2; exit}' "$PF_VMAILBOX" || true)
  if [[ -n "$existing" ]]; then
    existing=${existing%$'\\n'}
    [[ "$existing" == "$qdom/$quser/" ]] || die "$qaddr already maps to $existing; refusing to overwrite it."
  fi
  tmp=$(mktemp)
  awk -v a="$qaddr" -v p="$qdom/$quser/" '
    tolower($1)==tolower(a) { $2=p; found=1; print; next }
    { print }
    END { if (!found) print a, p }
  ' "$PF_VMAILBOX" > "$tmp"
  install -o root -g root -m 0644 "$tmp" "$PF_VMAILBOX"
  rm -f "$tmp"
  postmap "$PF_VMAILBOX"

  install -d -o vmail -g vmail -m 0700 "$qpath/cur" "$qpath/new" "$qpath/tmp"
  chown -R vmail:vmail "$qpath"
  chmod -R 0700 "$qpath"

  # Preserve an existing password. Only prompt when this mailbox has no login yet.
  if ! awk -F: -v u="$qaddr" 'tolower($1)==tolower(u) {found=1} END {exit !found}' "$DOVECOT_USERS"; then
    dovecot_set_password "$qaddr"
  else
    ok "Existing Dovecot password retained for $qaddr."
  fi
  doveadm mailbox create -u "$qaddr" INBOX 2>/dev/null || true
  doveadm mailbox subscribe -u "$qaddr" INBOX 2>/dev/null || true

  # Loopback-only SMTP reinjection endpoint. Empty milter overrides prevent loops.
  if ! grep -qF '127.0.0.1:10025 inet' /etc/postfix/master.cf; then
    cp -a /etc/postfix/master.cf "/etc/postfix/master.cf.bak.$(date +%Y%m%d%H%M%S)"
    cat >> /etc/postfix/master.cf <<'EOF'

# Rspamd quarantine reinjection: loopback only; bypass all Milters to prevent loops.
127.0.0.1:10025 inet n - y - - smtpd
  -o syslog_name=postfix/quarantine
  -o smtpd_milters=
  -o non_smtpd_milters=
  -o smtpd_client_restrictions=permit_mynetworks,reject
  -o smtpd_relay_restrictions=permit_mynetworks,reject_unauth_destination
  -o smtpd_recipient_restrictions=permit_mynetworks,reject_unauth_destination
EOF
  fi

  install -d -m 0755 /etc/rspamd/local.d
  configure_rspamd_history_file
  [[ -f /etc/rspamd/local.d/metadata_exporter.conf ]] && cp -a /etc/rspamd/local.d/metadata_exporter.conf "/etc/rspamd/local.d/metadata_exporter.conf.bak.$(date +%Y%m%d%H%M%S)"
  # local.d files are already inside metadata_exporter {}; do NOT nest that section.
  cat > /etc/rspamd/local.d/metadata_exporter.conf <<EOF
rules {
  QUARANTINE_REJECTED {
    backend = "send_mail";
    smtp = "127.0.0.1";
    smtp_port = 10025;
    mail_to = "$qaddr";
    mail_from = "rspamd-quarantine@$qdom";
    selector = "is_reject";
    formatter = "default";
    timeout = 25s;
    defer = true;
  }
}
EOF

  postfix check || die "Postfix configuration check failed."
  rspamadm configtest || die "Rspamd configuration test failed."
  systemctl restart dovecot
  systemctl restart postfix
  systemctl restart rspamd
  systemctl is-active --quiet dovecot || die "Dovecot failed to start."
  systemctl is-active --quiet postfix || die "Postfix failed to start."
  systemctl is-active --quiet rspamd || die "Rspamd failed to start."

  ok "Rejected-message quarantine configured for $qaddr."
  echo "  Maildir       : $qpath"
  echo "  SMTP listener : 127.0.0.1:10025 (loopback only, Milters disabled)"
  echo "  Rspamd rule   : is_reject / full original message / 25s timeout / defer on export failure"
  echo "  Redis         : enabled for Rspamd stateful features; Redis history module disabled"
  echo "  History       : file-based (Rspamd DBDIR/rspamd.history), 200 rows"
  echo "  Roundcube     : log in using $qaddr"
  warn "Test with a NEW GTUBE message sent to a hosted mailbox on port 25; expect SMTP 554 and a copy in this mailbox."
}

# =============================================================================
# RSPAMD WEB UI - Nginx reverse proxy to loopback-only controller
# =============================================================================
install_rspamd_web() {
  local port=${1:-${RSPAMD_WEB_PORT:-8081}} password hash
  [[ $port =~ ^[0-9]+$ ]] && ((port >= 1 && port <= 65535)) || die "Invalid Rspamd Web UI port: $port"
  [[ -x /usr/bin/rspamadm ]] || die "Rspamd is not installed. Run option 12 first."
  command -v nginx >/dev/null || apt-get install -y --no-install-recommends nginx >/dev/null
  if ss -ltn | awk '{print $4}' | grep -Eq "[:.]${port}$"; then
    # Allow reconfiguration when the port is already owned by this Rspamd vhost.
    if ! grep -qE "listen( \[::\])? ${port}([; ]|$)" /etc/nginx/sites-available/rspamd-webui 2>/dev/null; then
      die "Port $port is already in use. Choose another port."
    fi
  fi

  read -r -s -p "Set Rspamd Web UI password: " password; echo
  [[ -n $password && ${#password} -ge 12 ]] || die "Use a password of at least 12 characters."
  hash=$(rspamadm pw -p "$password" 2>/dev/null | tail -n1)
  [[ -n $hash ]] || die "Could not generate Rspamd controller password hash."

  install -d -m 0755 /etc/rspamd/local.d
  cat > /etc/rspamd/local.d/worker-controller.inc <<EOF
# Controller is reachable only from localhost; Nginx proxies the web UI.
bind_socket = "127.0.0.1:11334";
password = "$hash";
EOF
  systemctl restart rspamd
  systemctl is-active --quiet rspamd || die "Rspamd failed to restart."

  cat > /etc/nginx/sites-available/rspamd-webui <<EOF
server {
    listen ${port};
    listen [::]:${port};
    server_name _;
    access_log /var/log/nginx/rspamd-webui.access.log;
    error_log  /var/log/nginx/rspamd-webui.error.log;
    location / {
        proxy_pass http://127.0.0.1:11334;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
EOF
  ln -sfn /etc/nginx/sites-available/rspamd-webui /etc/nginx/sites-enabled/rspamd-webui
  nginx -t || die "Nginx configuration test failed."
  systemctl enable --now nginx
  systemctl reload nginx
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; then ufw allow "$port/tcp" >/dev/null; fi
  RSPAMD_WEB_PORT=$port
  save_conf
  unset password
  ok "Rspamd Web UI is available at http://SERVER-IP:$RSPAMD_WEB_PORT/"
  warn "Log in with the controller password you just set. Use HTTPS or restrict this port by firewall/VPN before public exposure."
}

# =============================================================================
# ROUNDCUBE + NGINX - Webmail UI (submits outbound mail to local KumoMTA)
# =============================================================================
install_php83() {
  local codename
  . /etc/os-release
  codename=${VERSION_CODENAME:-}
  [[ $codename == jammy || $codename == noble ]] || die "PHP 8.3 repository setup in this script supports Ubuntu 22.04/24.04 only (detected: ${codename:-unknown})."

  info "Configuring the packages.sury.org PHP repository and installing PHP 8.3-FPM..."
  apt-get update >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    ca-certificates curl lsb-release >/dev/null
  curl -fsSLo /tmp/debsuryorg-archive-keyring.deb \
    https://packages.sury.org/debsuryorg-archive-keyring.deb
  dpkg -i /tmp/debsuryorg-archive-keyring.deb >/dev/null
  cat > /etc/apt/sources.list.d/php-sury.list <<EOF
 deb [signed-by=/usr/share/keyrings/debsuryorg-archive-keyring.gpg] https://packages.sury.org/php/ $codename main
EOF
  sed -i 's/^ deb/deb/' /etc/apt/sources.list.d/php-sury.list
  apt-get update >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    php8.3-fpm php8.3-cli php8.3-common php8.3-curl php8.3-gd \
    php8.3-intl php8.3-mbstring php8.3-xml php8.3-zip \
    php8.3-mysql php8.3-bcmath php8.3-opcache php8.3-soap >/dev/null
  systemctl enable --now php8.3-fpm
  php8.3 -v | head -n 1
}

# =============================================================================
# ROUNDCUBE + NGINX + PHP 8.3 + MARIADB
# =============================================================================
install_roundcube() {
  local port=${1:-${RC_PORT:-8080}} php_sock site_conf rc_version=1.7.7
  local archive=/tmp/roundcubemail-${rc_version}-complete.tar.gz
  local archive_sha=cc9358a27cda7b3e62c4b6758897bc0f132fe58420d02b2e842be7e10a1dd3fb
  local db_name=roundcube db_user=roundcube db_pass des_key webroot=/var/www/roundcube/public_html
  [[ $port =~ ^[0-9]+$ ]] && ((port >= 1 && port <= 65535)) || die "Invalid Roundcube HTTP port: $port"
  RC_PORT=$port
  info "Installing Roundcube $rc_version, Nginx, PHP 8.3-FPM and MariaDB..."

  echo 'roundcube roundcube/dbconfig-install boolean false' | debconf-set-selections 2>/dev/null || true
  DEBIAN_FRONTEND=noninteractive apt-get update >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    nginx mariadb-server mariadb-client openssl curl ca-certificates tar >/dev/null

  # Roundcube 1.7.7 is installed with PHP 8.3; the Ubuntu-packaged 1.6 line is not used here.
  install_php83

  # Download the upstream complete release and verify its published SHA-256.
  if [[ ! -s $archive ]] || [[ $(sha256sum "$archive" | awk '{print $1}') != "$archive_sha" ]]; then
    rm -f "$archive"
    curl -fL --retry 3 --retry-delay 2 \
      "https://github.com/roundcube/roundcubemail/releases/download/${rc_version}/roundcubemail-${rc_version}-complete.tar.gz" \
      -o "$archive"
  fi
  echo "$archive_sha  $archive" | sha256sum -c - >/dev/null || die "Roundcube archive SHA-256 verification failed."

  install -d -m 0755 "/opt/roundcube-${rc_version}"
  tar -xzf "$archive" --strip-components=1 -C "/opt/roundcube-${rc_version}"
  [[ -f "/opt/roundcube-${rc_version}/public_html/index.php" ]] || die "Roundcube public_html/index.php missing from release archive."
  ln -sfn "/opt/roundcube-${rc_version}" /var/www/roundcube

  systemctl enable --now mariadb
  db_pass=$(openssl rand -hex 24)
  des_key=$(openssl rand -hex 24)
  mariadb <<SQL
CREATE DATABASE IF NOT EXISTS ${db_name} CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${db_user}'@'localhost' IDENTIFIED BY '${db_pass}';
ALTER USER '${db_user}'@'localhost' IDENTIFIED BY '${db_pass}';
GRANT ALL PRIVILEGES ON ${db_name}.* TO '${db_user}'@'localhost';
FLUSH PRIVILEGES;
SQL
  if ! mariadb -N -e "SHOW TABLES FROM ${db_name};" | grep -q .; then
    [[ -f /var/www/roundcube/SQL/mysql.initial.sql ]] || die "Roundcube MySQL schema SQL/mysql.initial.sql not found."
    mariadb "$db_name" < /var/www/roundcube/SQL/mysql.initial.sql
  fi

  install -d -o www-data -g www-data -m 0750 \
    /var/www/roundcube/temp /var/www/roundcube/logs
  cat > /var/www/roundcube/config/config.inc.php <<EOF
<?php
\$config = [];
\$config['db_dsnw'] = 'mysql://${db_user}:${db_pass}@localhost/${db_name}';
\$config['des_key'] = '${des_key}';
\$config['product_name'] = 'Netaport Webmail';
// Dovecot uses mandatory TLS; connect over local IMAPS.
\$config['imap_host'] = 'ssl://127.0.0.1:993';
\$config['imap_auth_type'] = 'LOGIN';
\$config['imap_conn_options'] = [
  'ssl' => [ 'verify_peer' => false, 'verify_peer_name' => false, 'allow_self_signed' => true ],
];
// Outbound mail is handed to the local KumoMTA listener.
\$config['smtp_host'] = '127.0.0.1:2525';
\$config['smtp_user'] = '';
\$config['smtp_pass'] = '';
\$config['support_url'] = '';
\$config['plugins'] = ['archive', 'zipdownload'];
\$config['skin'] = 'elastic';
\$config['temp_dir'] = '/var/www/roundcube/temp';
\$config['log_dir'] = '/var/www/roundcube/logs';
\$config['enable_installer'] = false;
EOF
  chown root:www-data /var/www/roundcube/config/config.inc.php
  chmod 0640 /var/www/roundcube/config/config.inc.php
  chown -R www-data:www-data /var/www/roundcube/temp /var/www/roundcube/logs
  chmod 0750 /var/www/roundcube/temp /var/www/roundcube/logs

  php_sock=/run/php/php8.3-fpm.sock
  [[ -S $php_sock ]] || die "PHP 8.3-FPM socket not found: $php_sock"
  site_conf=/etc/nginx/sites-available/roundcube-mailstack
  cat > "$site_conf" <<EOF
server {
    listen $RC_PORT;
    listen [::]:$RC_PORT;
    server_name _;
    root $webroot;
    index index.php;
    client_max_body_size 25m;

    access_log /var/log/nginx/roundcube-access.log;
    error_log  /var/log/nginx/roundcube-error.log;

    location ~ /\. { deny all; }
    location ~* ^/(?:config|temp|logs|SQL|bin|installer)/ { deny all; }
    location ~* \.(?:ini|log|sql|sh|inc|dist)$ { deny all; }

    # Roundcube 1.7 serves CSS/JS/images through /static.php/<asset-path>.
    # Nginx must pass PATH_INFO to PHP-FPM for this endpoint.
    location ~ ^/static\.php(/.*)$ {
        fastcgi_split_path_info ^(/static\.php)(/.*)$;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME \$document_root/static.php;
        fastcgi_param SCRIPT_NAME /static.php;
        fastcgi_param PATH_INFO \$fastcgi_path_info;
        fastcgi_pass unix:$php_sock;
    }

    location = /index.php {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:$php_sock;
    }

    # Do not expose any other PHP scripts.
    location ~ \.php$ { return 404; }
    location / { try_files \$uri \$uri/ /index.php?\$query_string; }
}
EOF
  ln -sfn "$site_conf" /etc/nginx/sites-enabled/roundcube-mailstack
  nginx -t || die "Nginx configuration test failed."
  systemctl enable --now nginx
  systemctl restart nginx php8.3-fpm

  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
    ufw allow "$RC_PORT/tcp" >/dev/null
  fi
  save_conf
  ok "Roundcube $rc_version installed at http://SERVER-IP:$RC_PORT/"
  ok "PHP-FPM: $(php8.3 -r 'echo PHP_VERSION;') | Database: MariaDB/${db_name}"
  warn "Roundcube metadata/contacts/preferences use MariaDB. Email message bodies remain in Dovecot Maildir storage."
  warn "Configure HTTPS before public production use. Roundcube currently submits through local KumoMTA port 2525 without SMTP AUTH; keep that listener restricted to trusted sources."
}

# =============================================================================
# KUMOMTA
# =============================================================================
install_kumo() {
  info "Installing KumoMTA..."
  apt-get install -y curl gnupg ca-certificates >/dev/null
  . /etc/os-release
  local n=22
  [[ ${VERSION_ID:-} == 24.* ]] && n=24

  fetch_repo() {
    curl -fsSL "https://openrepo.kumomta.com/kumomta-ubuntu-$1/public.gpg" \
      | gpg --yes --dearmor -o /usr/share/keyrings/kumomta.gpg \
      && curl -fsSL "https://openrepo.kumomta.com/files/kumomta-ubuntu$1.list" \
      > /etc/apt/sources.list.d/kumomta.list
  }
  if ! fetch_repo "$n"; then
    warn "Repo for Ubuntu $n not found, trying the Ubuntu 22 repo."
    fetch_repo 22 || die "Could not add the KumoMTA repo. See https://docs.kumomta.com/userguide/installation/linux/"
  fi
  apt-get update >/dev/null
  apt-get install -y kumomta >/dev/null
  mkdir -p "$POLICY" "$DKIM_DIR"
  ok "KumoMTA installed."
}

write_kumo_config() {
  info "Writing KumoMTA policy files..."

  # relay hosts as a lua list
  local relay_lua="'127.0.0.1'" ip
  IFS=',' read -ra _r <<< "$RELAY_HOSTS"
  for ip in "${_r[@]}"; do ip=${ip// /}; [[ -n $ip ]] && relay_lua+=", '$ip'"; done

  cat > "$POLICY/init.lua" <<'LUAEOF'
local kumo = require 'kumo'
local shaping = require 'policy-extras.shaping'
local sources = require 'policy-extras.sources'
local queue_module = require 'policy-extras.queue'
local dkim_sign = require 'policy-extras.dkim_sign'

local POLICY = '/opt/kumomta/etc/policy'
local KILL = POLICY .. '/DISABLE_ALL'
local DISABLED = POLICY .. '/disabled_senders.txt'

local shaper = shaping:setup_with_automation {
  publish = { 'http://127.0.0.1:8000' },
  subscribe = { 'http://127.0.0.1:8000' },
  extra_files = { POLICY .. '/shaping.toml' },
}
sources:setup { POLICY .. '/sources.toml' }
local queue_helper = queue_module:setup { POLICY .. '/queues.toml' }
local dkim_signer = dkim_sign:setup { POLICY .. '/dkim_data.toml' }

-- Kill-switch + disabled sender list (re-read every 10 seconds, no restart needed)
local get_state = kumo.memoize(function(_)
  local state = { all = false, senders = {} }
  local k = io.open(KILL, 'r')
  if k then
    k:close()
    state.all = true
  end
  local f = io.open(DISABLED, 'r')
  if f then
    for line in f:lines() do
      line = line:gsub('%s+', ''):lower()
      if line ~= '' then
        state.senders[line] = true
      end
    end
    f:close()
  end
  return state
end, { name = 'mailstack_state', ttl = '10 seconds', capacity = 1 })

local function enforce(msg)
  local st = get_state('x')
  if st.all then
    kumo.reject(451, '4.3.2 outbound sending is temporarily disabled')
  end
  local ok, sender = pcall(function()
    return msg:sender().email:lower()
  end)
  if ok and sender and st.senders[sender] then
    kumo.reject(550, '5.7.1 sender address disabled')
  end
end

kumo.on('init', function()
  kumo.define_spool { name = 'data', path = '/var/spool/kumomta/data', kind = 'RocksDB' }
  kumo.define_spool { name = 'meta', path = '/var/spool/kumomta/meta', kind = 'RocksDB' }

  kumo.configure_local_logs {
    log_dir = '/var/log/kumomta',
    max_segment_duration = '1 minute',
  }

  -- Submission listener (only your app servers are allowed to relay)
  kumo.start_esmtp_listener {
    listen = '0.0.0.0:2525',
    hostname = '@@HOSTNAME@@',
    relay_hosts = { @@RELAY@@ },
  }

  -- HTTP injection API + shaping automation (local only)
  kumo.start_http_listener {
    listen = '127.0.0.1:8000',
    trusted_hosts = { '127.0.0.1', '::1' },
  }
end)

kumo.on('get_egress_path_config', shaper.get_egress_path_config)
if shaper.should_enqueue_log_record then
  kumo.on('should_enqueue_log_record', shaper.should_enqueue_log_record)
end

kumo.on('smtp_server_message_received', function(msg)
  enforce(msg)
  queue_helper:apply(msg)
  dkim_signer(msg)
end)

kumo.on('http_message_generated', function(msg)
  enforce(msg)
  queue_helper:apply(msg)
  dkim_signer(msg)
end)
LUAEOF
  sed -i "s|@@HOSTNAME@@|$HOSTNAME_FQDN|; s|@@RELAY@@|$relay_lua|" "$POLICY/init.lua"

  # ---- sources.toml (one entry per sending IP) ----
  : > "$POLICY/sources.toml"
  local i=1
  for ip in $SEND_IPS; do
    cat >> "$POLICY/sources.toml" <<EOF
[source."ip-$i"]
source_address = "$ip"
ehlo_domain = "$HOSTNAME_FQDN"

EOF
    i=$((i + 1))
  done
  echo '[pool."default"]' >> "$POLICY/sources.toml"
  i=1
  for ip in $SEND_IPS; do
    echo "[pool.\"default\".\"ip-$i\"]" >> "$POLICY/sources.toml"
    i=$((i + 1))
  done

  cat > "$POLICY/queues.toml" <<'EOF'
[queue.default]
egress_pool = "default"
max_age = "3 days"
EOF

  cat > "$POLICY/shaping.toml" <<'EOF'
# Start modest and raise gradually as IP reputation builds.
["default"]
connection_limit = 20
max_connection_rate = "100/min"
max_deliveries_per_connection = 100
max_message_rate = "1000/min"
idle_timeout = "60s"
enable_tls = "OpportunisticInsecure"
consecutive_connection_failures_before_delay = 100

["gmail.com"]
connection_limit = 20
max_deliveries_per_connection = 50
max_message_rate = "2000/min"
EOF

  : > "$POLICY/dkim_data.toml"
  : > "$DISABLED_FILE"
  chown -R kumod:kumod "$POLICY" "$DKIM_DIR" 2>/dev/null || true
  ok "KumoMTA policy written."
}

kumo_add_domain_dkim() {
  local d=$1 sel=$2
  local dir="$DKIM_DIR/$d"
  mkdir -p "$dir"
  if [[ ! -f $dir/$sel.key ]]; then
    openssl genrsa -out "$dir/$sel.key" 2048 2>/dev/null
    openssl rsa -in "$dir/$sel.key" -pubout -out "$dir/$sel.pub" 2>/dev/null
    chmod 600 "$dir/$sel.key"
  fi
  chown -R kumod:kumod "$DKIM_DIR"

  if grep -q "^\[domain\.\"$d\"\]" "$POLICY/dkim_data.toml" 2>/dev/null; then
    warn "KumoMTA already has DKIM config for $d"
  else
    cat >> "$POLICY/dkim_data.toml" <<EOF
[domain."$d"]
selector = "$sel"
headers = ["From", "To", "Subject", "Date", "MIME-Version", "Content-Type", "Message-ID"]
algo = "sha256"

EOF
    chown kumod:kumod "$POLICY/dkim_data.toml"
    ok "KumoMTA: DKIM signing enabled for $d (selector $sel)"
  fi
}

kumo_restart() {
  systemctl enable kumomta >/dev/null 2>&1
  systemctl restart kumomta
  sleep 2
  if systemctl is-active --quiet kumomta; then
    ok "kumomta is running."
  else
    err "kumomta failed to start. Last log lines:"
    journalctl -u kumomta -n 15 --no-pager || true
  fi
}

# =============================================================================
# FIREWALL
# =============================================================================
setup_firewall() {
  info "Configuring UFW..."
  apt-get install -y ufw >/dev/null
  ufw allow "$SSH_PORT"/tcp >/dev/null
  ufw allow 25/tcp >/dev/null
  ufw allow 993/tcp >/dev/null
  IFS=',' read -ra _r <<< "$RELAY_HOSTS"
  local ip
  for ip in "${_r[@]}"; do
    ip=${ip// /}
    [[ -n $ip ]] && ufw allow from "$ip" to any port 2525 proto tcp >/dev/null
  done
  ufw --force enable >/dev/null
  ok "Firewall: SSH($SSH_PORT), 25 and 993 public; 2525 restricted to your app servers."
}

# =============================================================================
# DNS OUTPUT
# =============================================================================
print_dns() {
  local d=$1 sel=$2
  local pub spf="v=spf1" ip
  pub=$(openssl rsa -in "$DKIM_DIR/$d/$sel.key" -pubout -outform der 2>/dev/null | base64 -w0)
  for ip in $SEND_IPS; do spf+=" ip4:$ip"; done
  spf+=" -all"
  echo
  echo "${G}================ DNS records for $d ================${N}"
  echo "MX     $d.                      10 $HOSTNAME_FQDN."
  echo "TXT    $d.                      \"$spf\""
  echo "TXT    $sel._domainkey.$d.      \"v=DKIM1; k=rsa; p=$pub\""
  echo "TXT    _dmarc.$d.               \"v=DMARC1; p=none; rua=mailto:${DMARC_EMAIL:-dmarc@$d}\""
  echo
  echo "Once per server (not per domain):"
  for ip in $SEND_IPS; do
    echo "A      $HOSTNAME_FQDN.          $ip"
    echo "PTR    $ip                      $HOSTNAME_FQDN.   (set at your hosting provider)"
  done
  echo "${G}=====================================================${N}"
}

# =============================================================================
# 1) FRESH INSTALL
# =============================================================================
do_fresh_install() {
  echo
  echo "${B}----- FRESH INSTALL -----${N}"
  if [[ -f $CONF ]]; then
    warn "An existing installation was found."
    confirm "Re-run the fresh install anyway? (existing config will be overwritten)" || return
  fi

  . /etc/os-release
  [[ ${ID:-} == ubuntu ]] || warn "This script targets Ubuntu; detected ${PRETTY_NAME:-unknown}."

  local detected_ip=""
  detected_ip=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)
  valid_ipv4 "${detected_ip:-x}" || detected_ip=""

  ask_domain PRIMARY_DOMAIN "Primary domain (e.g. example.com)"
  ask_domain HOSTNAME_FQDN  "Mail server hostname (FQDN)" "mail.$PRIMARY_DOMAIN"

  local ips
  while :; do
    ask ips "Sending IPv4 address(es), comma separated (these must be on this server)" "$detected_ip"
    SEND_IPS=""; local good=1 ip
    IFS=',' read -ra _i <<< "$ips"
    for ip in "${_i[@]}"; do
      ip=${ip// /}
      if valid_ipv4 "$ip"; then SEND_IPS+="$ip "; else warn "Invalid IP: $ip"; good=0; fi
    done
    ((good)) && break
  done
  SEND_IPS=${SEND_IPS% }

  while :; do
    ask RELAY_HOSTS "App server IPs/CIDRs allowed to submit on port 2525, comma separated (e.g. 10.0.0.5,203.0.113.0/24)"
    local good=1
    IFS=',' read -ra _r <<< "$RELAY_HOSTS"
    for ip in "${_r[@]}"; do ip=${ip// /}; valid_ip_or_cidr "$ip" || { warn "Invalid: $ip"; good=0; }; done
    ((good)) && break
  done

  ask SELECTOR   "DKIM selector" "s1"
  ask DMARC_EMAIL "DMARC report address" "dmarc@$PRIMARY_DOMAIN"
  ask SSH_PORT   "Your SSH port (kept open in firewall)" "22"
  local want_fw=0; confirm "Configure and enable UFW firewall?" && want_fw=1
  local first_mb="" install_rc=0 install_rspamd_ui=0 install_quarantine=0
  ask first_mb "Create an inbound mailbox now (e.g. postmaster@$PRIMARY_DOMAIN), or type 'none'" "postmaster@$PRIMARY_DOMAIN"
  confirm "Install Roundcube webmail with PHP 8.3, MariaDB and Nginx?" && install_rc=1
  if ((install_rc)); then ask RC_PORT "Roundcube Nginx HTTP port" "8080"; fi
  confirm "Install Rspamd Web UI with Nginx reverse proxy?" && install_rspamd_ui=1
  if ((install_rspamd_ui)); then ask RSPAMD_WEB_PORT "Rspamd Web UI Nginx HTTP port" "8081"; fi
  confirm "Configure a quarantine mailbox for Rspamd-rejected messages?" && install_quarantine=1

  echo
  echo "${Y}Summary${N}"
  echo "  Primary domain : $PRIMARY_DOMAIN"
  echo "  Hostname       : $HOSTNAME_FQDN"
  echo "  Sending IPs    : $SEND_IPS"
  echo "  Relay hosts    : 127.0.0.1,$RELAY_HOSTS"
  echo "  DKIM selector  : $SELECTOR"
  echo "  Firewall       : $([[ $want_fw -eq 1 ]] && echo yes || echo no)"
  echo "  First mailbox  : $first_mb"
  confirm "Proceed with installation?" || { warn "Cancelled."; return; }

  hostnamectl set-hostname "$HOSTNAME_FQDN"
  info "Updating packages..."
  apt-get update >/dev/null
  apt-get install -y openssl curl >/dev/null

  save_conf
  install_postfix
  install_dovecot
  install_rspamd
  install_kumo
  write_kumo_config
  pf_add_domain "$PRIMARY_DOMAIN"
  kumo_add_domain_dkim "$PRIMARY_DOMAIN" "$SELECTOR"
  [[ $first_mb != none ]] && valid_email "${first_mb,,}" && pf_add_mailbox "${first_mb,,}"
  ((want_fw)) && setup_firewall
  kumo_restart
  ((install_rc)) && install_roundcube "$RC_PORT"
  ((install_rspamd_ui)) && install_rspamd_web "$RSPAMD_WEB_PORT"
  ((install_quarantine)) && configure_rspamd_quarantine

  print_dns "$PRIMARY_DOMAIN" "$SELECTOR"
  echo
  ok "Fresh install complete."
  echo "Test sending:  swaks --server 127.0.0.1:2525 --from test@$PRIMARY_DOMAIN --to you@gmail.com"
  warn "Warm up new IPs slowly and send only to opted-in recipients."
}

# =============================================================================
# 2) ADD DOMAIN
# =============================================================================
do_add_domain() {
  need_installed
  echo; echo "${B}----- ADD DOMAIN -----${N}"
  local d sel mb
  ask_domain d "New domain"
  ask sel "DKIM selector" "$SELECTOR"
  ask mb  "Create inbound mailbox (e.g. postmaster@$d), or 'none'" "postmaster@$d"

  pf_add_domain "$d"
  kumo_add_domain_dkim "$d" "$sel"
  [[ $mb != none ]] && valid_email "${mb,,}" && pf_add_mailbox "${mb,,}"
  systemctl reload kumomta 2>/dev/null || systemctl restart kumomta
  print_dns "$d" "$sel"
}

# =============================================================================
# 3) ADD EMAIL
# =============================================================================
do_add_email() {
  need_installed
  echo; echo "${B}----- ADD EMAIL ADDRESS -----${N}"
  local addr dom
  while :; do
    ask addr "Email address (e.g. support@example.com)"
    addr=${addr,,}
    valid_email "$addr" && break
    warn "Invalid email address."
  done
  dom=${addr#*@}

  if ! grep -qiE "^${dom//./\\.}[[:space:]]" "$PF_VDOMAINS"; then
    warn "Domain $dom is not configured yet."
    if confirm "Add domain $dom now?"; then
      local sel; ask sel "DKIM selector" "$SELECTOR"
      pf_add_domain "$dom"
      kumo_add_domain_dkim "$dom" "$sel"
      systemctl reload kumomta 2>/dev/null || systemctl restart kumomta
      print_dns "$dom" "$sel"
    else
      return
    fi
  fi

  pf_add_mailbox "$addr"
  # make sure it is not on the disabled list
  sed -i "/^${addr//./\\.}\$/Id" "$DISABLED_FILE" 2>/dev/null || true
  ok "$addr can receive mail (Postfix) and send from any app via KumoMTA (port 2525)."
}

# =============================================================================
# 4) DISABLE EMAIL
# =============================================================================
do_disable_email() {
  need_installed
  echo; echo "${B}----- DISABLE EMAIL ADDRESS -----${N}"
  local addr
  while :; do
    ask addr "Email address to disable"
    addr=${addr,,}
    valid_email "$addr" && break
    warn "Invalid email address."
  done

  # outbound: reject at KumoMTA
  grep -qxi "$addr" "$DISABLED_FILE" 2>/dev/null || echo "$addr" >> "$DISABLED_FILE"
  chown kumod:kumod "$DISABLED_FILE" 2>/dev/null || true
  ok "Outbound: $addr is blocked in KumoMTA (takes effect within ~10 seconds)."

  # inbound: remove mailbox mapping (mail is rejected, files are kept)
  if grep -qiE "^${addr//./\\.}[[:space:]]" "$PF_VMAILBOX"; then
    sed -i "/^${addr//./\\.}[[:space:]]/Id" "$PF_VMAILBOX"
    postmap "$PF_VMAILBOX"
    systemctl reload postfix
    ok "Inbound: Postfix now rejects mail for $addr (existing Maildir kept)."
  fi
  # Also remove IMAP authentication so a disabled mailbox cannot log in.
  if [[ -f $DOVECOT_USERS ]]; then
    local tmp; tmp=$(mktemp)
    awk -F: -v u="$addr" '$1 != u {print}' "$DOVECOT_USERS" > "$tmp"
    install -o root -g dovecot -m 640 "$tmp" "$DOVECOT_USERS"
    rm -f "$tmp"
    ok "IMAP login disabled for $addr."
  fi
}

# =============================================================================
# 5) DISABLE ALL
# =============================================================================
do_disable_all() {
  need_installed
  echo; echo "${B}----- DISABLE ALL EMAIL -----${N}"
  warn "This blocks ALL outbound submissions in KumoMTA."
  confirm "Continue?" || return
  touch "$KILL_FILE"; chown kumod:kumod "$KILL_FILE" 2>/dev/null || true
  ok "Kill switch ON: KumoMTA rejects new messages (within ~10 seconds)."

  if confirm "Also stop kumod completely, so already queued mail stops too?"; then
    systemctl stop kumomta; ok "kumod stopped."
  fi
  if confirm "Also stop Postfix (stop receiving inbound mail)?"; then
    systemctl stop postfix; ok "Postfix stopped."
  fi
}

# =============================================================================
# 6) RE-ENABLE
# =============================================================================
do_reenable() {
  need_installed
  echo; echo "${B}----- RE-ENABLE -----${N}"
  echo "  1) Re-enable ALL (remove kill switch, start services)"
  echo "  2) Re-enable one email address (outbound; re-add mailbox via option 3)"
  local c; ask c "Choose" "1"
  case $c in
    1)
      rm -f "$KILL_FILE"
      systemctl start kumomta postfix
      ok "Kill switch OFF, services started."
      ;;
    2)
      local addr; ask addr "Email address"
      addr=${addr,,}
      sed -i "/^${addr//./\\.}\$/Id" "$DISABLED_FILE"
      ok "$addr is no longer blocked for sending. Use option 3 to restore its inbound mailbox."
      ;;
    *) warn "Invalid choice." ;;
  esac
}

# =============================================================================
# 7) STATUS
# =============================================================================
do_status() {
  need_installed
  echo; echo "${B}----- STATUS -----${N}"
  for s in postfix kumomta dovecot rspamd redis-server; do
    if systemctl is-active --quiet "$s"; then echo "  $s : ${G}running${N}"; else echo "  $s : ${R}stopped${N}"; fi
  done
  [[ -f $KILL_FILE ]] && echo "  Kill switch : ${R}ON (all sending disabled)${N}" || echo "  Kill switch : ${G}off${N}"
  echo "  Hostname    : $HOSTNAME_FQDN"
  echo "  Sending IPs : $SEND_IPS"
  echo "  Postfix outbound: relayhost=$(postconf -h relayhost 2>/dev/null || echo unknown)"
  echo "  Postfix transport: default=$(postconf -h default_transport 2>/dev/null || echo unknown), relay=$(postconf -h relay_transport 2>/dev/null || echo unknown)"
  echo "  Rspamd      : inbound Postfix SMTP only (smtpd_milters); non_smtpd_milters disabled"
  if systemctl is-active --quiet redis-server; then echo "  Redis       : active (Rspamd stateful features)"; else echo "  Redis       : inactive"; fi
  [[ -f /etc/rspamd/local.d/history_redis.conf ]] && echo "  Rspamd history: Redis module disabled (file history configured)"
  [[ -f /etc/rspamd/local.d/metadata_exporter.conf ]] && echo "  Quarantine  : exporter configured ($(postconf -M 2>/dev/null | grep -c '127.0.0.1:10025/inet' || true) reinjection listener entry)" || echo "  Quarantine  : not configured"
  [[ -n "${RC_PORT:-}" ]] && echo "  Roundcube   : http://SERVER-IP:$RC_PORT/"
  [[ -n "${RSPAMD_WEB_PORT:-}" ]] && echo "  Rspamd UI   : http://SERVER-IP:$RSPAMD_WEB_PORT/"
  echo; echo "  Domains:";            awk '{print "    - "$1}' "$PF_VDOMAINS"
  echo; echo "  Inbound mailboxes:";  awk '{print "    - "$1}' "$PF_VMAILBOX"
  echo; echo "  Dovecot password accounts:"
  if [[ -s $DOVECOT_USERS ]]; then
    cut -d: -f1 "$DOVECOT_USERS" | sed 's/^/    - /'
  else
    echo "    (none)"
  fi
  echo; echo "  Disabled senders:";   if [[ -s $DISABLED_FILE ]]; then sed 's/^/    - /' "$DISABLED_FILE"; else echo "    (none)"; fi
  echo; echo "  Listening ports:";    ss -ltn | grep -E ":(25|993|2525|10025|${RC_PORT:-8080})[[:space:]]" | sed "s/^/    /" || true
}

# =============================================================================
# MENU
# =============================================================================
while :; do
  echo
  echo "${G}=========== Postfix (in + Kumo relay) + KumoMTA (out) manager ===========${N}"
  echo "  1) Fresh install"
  echo "  2) Add domain"
  echo "  3) Add email address"
  echo "  4) Disable an email address"
  echo "  5) Disable ALL email"
  echo "  6) Re-enable (all / one address)"
  echo "  7) Status"
  echo "  8) Reset mailbox password"
  echo "  9) List mailboxes"
  echo " 10) Remove mailbox"
  echo " 11) Rspamd status / test"
  echo " 12) Install / reconfigure Rspamd (inbound only)"
  echo " 13) Install / reconfigure Roundcube + PHP 8.3 + MariaDB + Nginx (choose HTTP port)"
  echo " 14) Install / reconfigure Rspamd Web UI + Nginx (choose HTTP port)"
  echo " 15) Enforce Postfix outbound via KumoMTA only"
  echo " 16) Configure Rspamd rejected-message quarantine"
  echo "  0) Exit"
  read -r -p "Select an option: " choice || exit 0
  case $choice in
    1) do_fresh_install ;;
    2) do_add_domain ;;
    3) do_add_email ;;
    4) do_disable_email ;;
    5) do_disable_all ;;
    6) do_reenable ;;
    7) do_status ;;
    8) need_installed; dovecot_reset_password_menu ;;
    9) need_installed; dovecot_list_mailboxes ;;
    10) need_installed; dovecot_delete_mailbox_menu ;;
    11) systemctl status rspamd --no-pager; rspamc stat 2>/dev/null || true; rspamadm configtest ;;
    12) need_installed; install_rspamd ;;
    13) need_installed; ask RC_PORT "Roundcube Nginx HTTP port" "${RC_PORT:-8080}"; install_roundcube "$RC_PORT" ;;
    14) need_installed; ask RSPAMD_WEB_PORT "Rspamd Web UI Nginx HTTP port" "${RSPAMD_WEB_PORT:-8081}"; install_rspamd_web "$RSPAMD_WEB_PORT" ;;
    15) configure_postfix_kumo_relay ;;
    16) configure_rspamd_quarantine ;;
    0) exit 0 ;;
    *) warn "Invalid option." ;;
  esac
done
