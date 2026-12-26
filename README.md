# Mailstack Installer

Automated self-hosted mail server installation and management for **Ubuntu 22.04 and Ubuntu 24.04**.

Mailstack uses Postfix for inbound email, KumoMTA for outbound email delivery, Dovecot for IMAP mailbox access, and Rspamd with Redis for inbound spam filtering. Optional components include Roundcube webmail and the Rspamd Web UI.

## Features

- Automated installation of the core mail server components.
- Multiple hosted domains.
- Virtual email mailbox creation and management.
- Inbound SMTP using Postfix.
- Outbound email delivery using KumoMTA.
- IMAP access using Dovecot over TLS.
- Inbound spam filtering using Rspamd.
- Redis integration for Rspamd stateful features.
- DKIM key generation and signing through KumoMTA.
- SPF, DKIM and DMARC DNS record generation.
- Per-email-address outbound sending control.
- Global outbound email kill switch.
- Mailbox password reset and mailbox removal.
- Optional Roundcube webmail.
- Optional Rspamd Web UI.
- Optional rejected-message quarantine mailbox.
- UFW firewall configuration.
- Postfix outbound routing enforcement through KumoMTA.

## Architecture

```text
                    INTERNET
                       |
          +------------+-------------+
          |                          |
       INBOUND                    OUTBOUND
          |                          |
      SMTP :25                  Applications
          |                          |
       POSTFIX                  KumoMTA :2525
          |                          |
     Rspamd Milter                  DKIM
          |                          |
       Redis                    Queue / Shaping
          |                          |
       Dovecot                       |
      IMAPS :993                     |
          |                          |
      Maildir Storage                |
          |                          |
      Roundcube                      |
      Webmail                        |
                                     |
                              Remote Mail Servers
```

### Component responsibilities

| Component | Purpose | Port |
|---|---|---:|
| Postfix | Inbound SMTP and local mailbox delivery | 25 |
| KumoMTA | Outbound SMTP delivery | 2525 |
| Dovecot | IMAP mailbox access | 993 |
| Rspamd | Inbound spam filtering | 11332 |
| Rspamd Controller | Local administration API | 11334 |
| Redis | Rspamd stateful storage | 6379 |
| KumoMTA HTTP | Local injection and shaping API | 8000 |
| Quarantine reinjection | Local Postfix reinjection listener | 10025 |
| Roundcube | Optional webmail | 8080 |
| Rspamd Web UI | Optional administration interface | 8081 |

Ports 11332, 11334, 6379 and 8000 are configured for local access. The KumoMTA submission listener uses port 2525 and is restricted by its relay-host configuration.

## Requirements

- Ubuntu 22.04 LTS or Ubuntu 24.04 LTS.
- Root or sudo access.
- Public IPv4 address assigned to the mail server.
- A domain name.
- Correct DNS management access.
- Valid PTR/rDNS configuration from your hosting provider.
- Access to the required package repositories.
- Sufficient server resources for the expected email workload.

A valid hostname is recommended:

```text
mail.example.com
```

The hostname should resolve to the server's public IP address.

## Installation

### 1. Download the installer

```bash
sudo apt update
sudo apt install -y curl
```

Download the script from your GitHub repository:

```bash
curl -fLO https://raw.githubusercontent.com/YOUR_USERNAME/mailstack-installer/main/mailstack.sh
```

### 2. Make the script executable

```bash
chmod +x mailstack.sh
```

### 3. Run the installer

```bash
sudo ./mailstack.sh
```

Alternatively:

```bash
sudo bash mailstack.sh
```

The script requires root privileges and provides an interactive management menu.

## Fresh Installation

Select:

```text
1) Fresh install
```

The installer requests the following configuration:

| Setting | Example |
|---|---|
| Primary domain | example.com |
| Mail server hostname | mail.example.com |
| Sending IPv4 address | 203.0.113.10 |
| Application relay hosts | 10.0.0.5 |
| DKIM selector | s1 |
| DMARC report address | dmarc@example.com |
| SSH port | 22 |
| Initial mailbox | postmaster@example.com |
| Roundcube | Optional |
| Rspamd Web UI | Optional |
| Quarantine mailbox | Optional |
| UFW firewall | Optional |

Review the installation summary and confirm before proceeding.

The installer configures the selected components and prints the DNS records required for the domain.

## Management Menu

After installation, run the script again:

```bash
sudo bash mailstack.sh
```

Available options:

| Option | Function |
|---:|---|
| 1 | Fresh install |
| 2 | Add domain |
| 3 | Add email address |
| 4 | Disable an email address |
| 5 | Disable all email sending |
| 6 | Re-enable one address or all email |
| 7 | Display server status |
| 8 | Reset mailbox password |
| 9 | List mailboxes |
| 10 | Remove mailbox |
| 11 | Rspamd status and test |
| 12 | Install or reconfigure Rspamd |
| 13 | Install or reconfigure Roundcube |
| 14 | Install or reconfigure Rspamd Web UI |
| 15 | Enforce Postfix outbound through KumoMTA |
| 16 | Configure Rspamd rejected-message quarantine |
| 0 | Exit |

## Domain Management

Select:

```text
2) Add domain
```

The script configures the new domain in Postfix and generates a DKIM key and KumoMTA signing configuration.

It can also create an initial mailbox for the new domain.

The installer prints the DNS records for the domain after configuration.

## Mailbox Management

### Add a mailbox

Select:

```text
3) Add email address
```

Example:

```text
support@example.com
```

The script creates the virtual mailbox mapping, Maildir storage and Dovecot password account.

### Reset a mailbox password

Select:

```text
8) Reset mailbox password
```

Dovecot generates a SHA512-CRYPT password hash.

### List mailboxes

Select:

```text
9) List mailboxes
```

Displays configured mailbox mappings and Dovecot authentication accounts.

### Remove a mailbox

Select:

```text
10) Remove mailbox
```

The script removes the mailbox mapping and disables its Dovecot login. Existing mail files are retained initially.

It then offers the option to permanently delete the stored messages. This deletion cannot be undone.

## Sending Controls

Mailstack includes per-sender and global outbound sending controls through KumoMTA.

### Disable one email address

Select:

```text
4) Disable an email address
```

The selected sender is disabled for outbound sending.

### Disable all outbound email

Select:

```text
5) Disable ALL email
```

This activates the global outbound kill switch.

### Re-enable sending

Select:

```text
6) Re-enable (all / one address)
```

Allows re-enabling all outbound sending or an individual sender.

The KumoMTA policy checks the control files periodically, so these changes do not require a KumoMTA restart.

## Rspamd Spam Filtering

Rspamd is configured for inbound Postfix SMTP sessions.

The integration uses:

- Postfix SMTP Milter.
- Rspamd proxy worker.
- Redis for stateful features.
- Conservative initial spam thresholds.
- Local-only controller access.

Configured initial thresholds:

| Action | Score |
|---|---:|
| Greylist | 4 |
| Add spam header | 6 |
| Reject | 15 |

**Important:** Rspamd is configured for inbound Postfix mail only. It is not integrated with KumoMTA outbound delivery in this script.

### Rspamd management

Select:

```text
11) Rspamd status / test
```

The script displays the service status, statistics and configuration test.

To install or reconfigure Rspamd:

```text
12) Install / reconfigure Rspamd
```

## Rspamd Web UI

Select:

```text
14) Install / reconfigure Rspamd Web UI
```

The script configures:

- Nginx reverse proxy.
- Rspamd controller password.
- Password hashing with rspamadm.
- Local-only Rspamd controller.
- Configurable HTTP port.

Default URL:

```text
http://SERVER-IP:8081/
```

Use HTTPS or restrict access through a firewall or VPN before exposing this interface publicly.

## Rejected-Message Quarantine

Select:

```text
16) Configure Rspamd rejected-message quarantine
```

This feature configures a dedicated quarantine mailbox for messages rejected by Rspamd.

It uses:

- A dedicated Dovecot Maildir.
- Rspamd metadata exporter.
- Local Postfix reinjection listener on port 10025.
- File-based Rspamd history.
- Redis for other Rspamd stateful features.

The quarantine reinjection listener is configured on loopback and disables Milters to prevent processing loops.

The script recommends testing with a new GTUBE test message sent to a hosted mailbox.

## Roundcube Webmail

Roundcube can be installed during fresh installation or later through:

```text
13) Install / reconfigure Roundcube
```

The installer configures:

- Roundcube 1.7.7.
- PHP 8.3-FPM.
- MariaDB.
- Nginx.
- IMAPS connection to local Dovecot.
- Outbound SMTP submission to local KumoMTA.
- Configurable HTTP port.

Default URL:

```text
http://SERVER-IP:8080/
```

Roundcube uses MariaDB for its metadata, contacts and preferences. Actual email messages remain in Dovecot Maildir storage.

The configured Roundcube SMTP connection does not use SMTP AUTH. Keep the KumoMTA submission listener restricted to trusted application servers.

## DNS Configuration

After installation or adding a domain, the script displays the DNS records that need to be configured.

Example:

### MX Record

| Type | Name | Value | Priority |
|---|---|---|---:|
| MX | @ | mail.example.com | 10 |

### A Record

| Type | Name | Value |
|---|---|---|
| A | mail | YOUR_SERVER_IP |

### SPF Record

```text
v=spf1 ip4:YOUR_SERVER_IP -all
```

### DKIM Record

The installer generates a DKIM public key and displays the TXT record.

Example:

```text
s1._domainkey.example.com
```

Publish the complete TXT value printed by the script.

### DMARC Record

```text
v=DMARC1; p=none; rua=mailto:dmarc@example.com
```

The initial policy is `p=none`, allowing reporting without enforcing quarantine or rejection.

### PTR / Reverse DNS

Configure reverse DNS with your hosting provider:

```text
YOUR_SERVER_IP -> mail.example.com
```

The PTR record is not automatically configured by this script.

## Firewall

The installer can optionally configure UFW.

The intended rules are:

| Port | Protocol | Access |
|---:|---|---|
| 22 | TCP | SSH, configurable port |
| 25 | TCP | Public inbound SMTP |
| 993 | TCP | Public IMAPS |
| 2525 | TCP | Restricted to configured application relay hosts |

Optional web interfaces may also open their configured HTTP ports when UFW is active.

Do not expose internal services such as Redis, the Rspamd controller or KumoMTA's local HTTP API directly to the Internet.

## Configuration and Data Paths

| Path | Purpose |
|---|---|
| `/etc/mailstack.conf` | Main installer configuration |
| `/etc/postfix/virtual_domains` | Hosted domains |
| `/etc/postfix/vmailbox` | Virtual mailbox mappings |
| `/var/mail/vhosts/` | Mailbox Maildir storage |
| `/etc/dovecot/mail-users` | Dovecot mailbox authentication |
| `/etc/dovecot/conf.d/99-mailstack.conf` | Mailstack Dovecot configuration |
| `/opt/kumomta/etc/policy/` | KumoMTA policy files |
| `/opt/kumomta/etc/dkim/` | DKIM private and public keys |
| `/opt/kumomta/etc/policy/DISABLE_ALL` | Global outbound kill switch |
| `/opt/kumomta/etc/policy/disabled_senders.txt` | Disabled sender addresses |
| `/etc/rspamd/local.d/` | Rspamd configuration |
| `/etc/nginx/sites-available/` | Optional web interface configurations |
| `/var/www/roundcube/` | Roundcube application |
| `/var/spool/kumomta/` | KumoMTA spool data |
| `/var/log/kumomta/` | KumoMTA logs |

## Service Management

Check services:

```bash
systemctl status postfix
systemctl status dovecot
systemctl status kumomta
systemctl status rspamd
systemctl status redis-server
systemctl status nginx
systemctl status php8.3-fpm
systemctl status mariadb
```

Restart services:

```bash
systemctl restart postfix
systemctl restart dovecot
systemctl restart kumomta
systemctl restart rspamd
```

View logs:

```bash
journalctl -u postfix -f
journalctl -u dovecot -f
journalctl -u kumomta -f
journalctl -u rspamd -f
```

Check listening ports:

```bash
ss -lntp
```

Check Postfix configuration:

```bash
postfix check
postconf -n
```

Check Rspamd configuration:

```bash
rspamadm configtest
```

## Testing

### Test inbound SMTP connectivity

```bash
nc -vz mail.example.com 25
```

### Test IMAPS connectivity

```bash
openssl s_client -connect mail.example.com:993 -servername mail.example.com
```

### Test outbound submission to KumoMTA

```bash
swaks \
  --server 127.0.0.1:2525 \
  --from test@example.com \
  --to your-address@gmail.com
```

### Test DNS

```bash
dig MX example.com
dig TXT example.com
dig TXT s1._domainkey.example.com
dig TXT _dmarc.example.com
dig -x YOUR_SERVER_IP
```

Install `swaks` if required:

```bash
apt install -y swaks
```

## Security Considerations

This installer configures a functional mail server stack, but a successful installation does not automatically mean the server is production-ready.

Before production use:

1. Install a trusted TLS certificate for the mail hostname. The script uses Ubuntu's snakeoil certificate if a matching Let's Encrypt certificate is not available.
2. Configure HTTPS for Roundcube and the Rspamd Web UI before public exposure.
3. Restrict KumoMTA port 2525 to trusted application servers.
4. Keep Redis, Rspamd controller and KumoMTA HTTP interfaces private.
5. Review KumoMTA TLS settings. The generated shaping configuration uses `OpportunisticInsecure`; change and test this according to your security requirements.
6. Review Roundcube's local IMAPS certificate verification settings and use trusted certificates.
7. Protect DKIM private keys and backup files.
8. Back up mailbox data, configuration, DKIM keys and KumoMTA spool data.
9. Configure correct PTR, SPF, DKIM and DMARC records.
10. Monitor queues, logs, disk space, IP reputation and delivery errors.
11. Send only to recipients who have opted in and follow applicable email and anti-spam laws.

The script does not automatically configure a complete HTTPS certificate lifecycle, DMARC enforcement policy, or a full production monitoring system.

## Important Notes

- The script targets Ubuntu 22.04 and 24.04.
- The fresh-install option can overwrite existing mail configuration after confirmation. Do not run it casually on an existing mail server.
- The installer modifies system-level Postfix, Dovecot, KumoMTA, Rspamd, firewall and package repository configuration.
- Keep a backup before reconfiguration.
- The global kill switch controls KumoMTA outbound sending; it does not stop inbound mail reception.
- Rspamd filtering applies to inbound Postfix SMTP only.
- Roundcube and Rspamd Web UI are optional.
- KumoMTA installation depends on its package repository and licensing/usage requirements. Review the upstream project documentation before deployment.

## GitHub Repository Structure

Recommended structure:

```text
mailstack-installer/
│
├── mailstack.sh
├── install-mailwizz.sh
├── README.md
├── LICENSE
└── .gitignore
```

---

# MailWizz Installer

Automated installation of the **MailWizz Email Marketing Application** on Ubuntu 24.04 using Nginx, PHP-FPM and MariaDB.

This installer deploys MailWizz directly on the server without Docker or containers.

It is designed to simplify application deployment, configure the web server and database, and prepare the MailWizz web installer.

**Important:** MailWizz is a paid commercial product. You must purchase it and download its installation ZIP from your CodeCanyon account. This script does not download or provide the MailWizz application itself.

## Features

- Automated MailWizz application deployment.
- Ubuntu 24.04 support.
- Bare-metal installation without Docker.
- Nginx web server configuration.
- PHP-FPM installation and configuration.
- MariaDB database setup.
- Automatic database credential generation.
- Persistent database credentials across reruns.
- Configurable application HTTP port.
- Nginx virtual host configuration.
- PHP-FPM performance settings.
- MailWizz application file extraction.
- Existing application file update support.
- Preservation of existing application configuration and uploaded files during updates.
- Automatic MailWizz cron job configuration.
- UFW port opening when the firewall is active.
- Installation summary with database connection details.

## Architecture

```text
                 INTERNET
                    |
                    |
                NGINX
               HTTP Port
                  8080
                    |
                    |
               PHP-FPM
                    |
          +---------+----------+
          |                    |
      MailWizz App          MariaDB
          |                    |
          |                 Database
          |
     Application Cron
       Every Minute
          |
          |
   MailWizz Console
```

### Component details

| Component | Purpose |
|---|---|
| MailWizz | Email marketing application |
| Nginx | Web server and reverse proxy |
| PHP-FPM | PHP application execution |
| MariaDB | Application database |
| Cron | Automated MailWizz background tasks |
| UFW | Optional firewall port configuration |

## Requirements

- Ubuntu 24.04.
- Root or sudo privileges.
- Public IP address or domain name.
- MailWizz commercial license.
- MailWizz application ZIP downloaded from CodeCanyon.
- Sufficient disk space for application files, uploads, logs and database.
- Access to Ubuntu package repositories.

## MailWizz Application Download

MailWizz is a paid CodeCanyon product, so the installer cannot automatically download the application.

Download the application from your CodeCanyon account:

1. Log in to your CodeCanyon account.
2. Open your Downloads page.
3. Download the MailWizz Email Marketing Application package.
4. Locate the downloaded ZIP file.

Expected filename pattern:

```text
codecanyon-zZEBMvrz-mailwizz-email-marketing-application.zip
```

The script searches for a matching ZIP file in:

```text
Same directory as the script
/root
/tmp
Current working directory
```

Place the downloaded ZIP in one of these locations before running the installer.

## Installation

### 1. Download the installer script

```bash
curl -fLO https://raw.githubusercontent.com/YOUR_USERNAME/mailstack-installer/main/install-mailwizz.sh
```

### 2. Place the MailWizz ZIP file

For example, if the ZIP is in your Downloads directory, copy it to `/root`:

```bash
sudo cp codecanyon-zZEBMvrz-mailwizz-email-marketing-application.zip /root/
```

Alternatively, place it in the same directory as `install-mailwizz.sh`.

### 3. Make the installer executable

```bash
chmod +x install-mailwizz.sh
```

### 4. Run the installer

Default installation:

```bash
sudo ./install-mailwizz.sh
```

Install with a specific MailWizz version and HTTP port:

```bash
sudo ./install-mailwizz.sh --version 3.0.8 --port 8080
```

Short options:

```bash
sudo ./install-mailwizz.sh -v 3.0.8 -p 8080
```

### 5. View help

```bash
sudo ./install-mailwizz.sh --help
```

## Command-Line Options

| Option | Description | Default |
|---|---|---|
| `-v`, `--version` | MailWizz version | `3.0.8` |
| `-p`, `--port` | Nginx HTTP port | `8080` |
| `-h`, `--help` | Display usage information | — |

Example:

```bash
sudo bash install-mailwizz.sh --version 3.0.8 --port 8090
```

The installer checks whether the requested port is already in use and exits if another service owns it.

## Installation Process

The script performs the following operations:

1. Checks root privileges and validates the HTTP port.
2. Locates the MailWizz ZIP package.
3. Installs Nginx and MariaDB.
4. Installs PHP-FPM and required PHP extensions.
5. Configures PHP-FPM settings.
6. Creates the MailWizz database and database user.
7. Generates a random database password.
8. Extracts the MailWizz application files.
9. Configures application directory permissions.
10. Creates the Nginx server configuration.
11. Enables the configured HTTP port in UFW if UFW is already active.
12. Installs the MailWizz cron job.
13. Displays the web installer URL and database connection details.

## PHP Configuration

The installer configures PHP-FPM and creates:

```text
/etc/php/<PHP_VERSION>/fpm/conf.d/99-mailwizz.ini
```

Configured PHP values:

| PHP Setting | Value |
|---|---:|
| `memory_limit` | 256M |
| `max_execution_time` | 300 |
| `upload_max_filesize` | 64M |
| `post_max_size` | 64M |

The script installs the PHP packages available through the configured Ubuntu repositories and uses the detected PHP-FPM version.

## Database Configuration

The installer creates:

| Setting | Value |
|---|---|
| Database | `mailwizz` |
| Database user | `mailwizz` |
| Database host | `localhost` |
| Character set | `utf8mb4` |
| Collation | `utf8mb4_unicode_ci` |

A random database password is generated automatically.

Database credentials are saved in:

```text
/root/.mailwizz-credentials
```

The file is protected with permissions `600`.

On subsequent runs, the installer reuses the existing credentials.

**Important:** Keep this file private and include it in secure backups. Never commit it to GitHub.

## Application Installation Directory

MailWizz is installed in:

```text
/var/www/mailwizz
```

Important application directories include:

| Directory | Purpose |
|---|---|
| `apps/` | Core application code |
| `apps/common/config/` | Application configuration |
| `apps/common/runtime/` | Runtime and cache |
| `frontend/` | Frontend application |
| `backend/` | Administration panel |
| `customer/` | Customer area |
| `install/` | Web-based installer |
| `api/` | API application |

The installer creates required writable directories and applies ownership and permissions for the Nginx/PHP-FPM `www-data` account.

## Nginx Configuration

Nginx configuration:

```text
/etc/nginx/sites-available/mailwizz.conf
```

Enabled site:

```text
/etc/nginx/sites-enabled/mailwizz.conf
```

Default HTTP port:

```text
8080
```

The configuration includes routing for:

- Main application.
- Backend administration.
- Customer area.
- API.
- Installation interface.

It also blocks direct access to internal application code and dotfiles.

Validate Nginx:

```bash
nginx -t
```

Reload Nginx:

```bash
systemctl reload nginx
```

## MailWizz Web Installer

After the script completes, open:

```text
http://SERVER-IP:8080/install/
```

Use the database information displayed by the installer:

| Setting | Value |
|---|---|
| Database host | `localhost` |
| Database name | `mailwizz` |
| Database username | `mailwizz` |
| Database password | See installation output or credentials file |

Complete the MailWizz installation using the application's web interface.

After successful installation, remove the installer directory:

```bash
rm -rf /var/www/mailwizz/install
```

Then access the administration panel:

```text
http://SERVER-IP:8080/backend/
```

Configure the application according to your MailWizz license and deployment requirements.

## Cron Configuration

The installer automatically configures the MailWizz cron job for the `www-data` user.

The scheduled command runs every minute:

```bash
* * * * * /usr/bin/php -q /var/www/mailwizz/apps/console/console.php cron >/dev/null 2>&1
```

Check the cron configuration:

```bash
crontab -u www-data -l
```

Check cron service:

```bash
systemctl status cron
```

MailWizz uses its cron process for scheduled application tasks. Ensure cron remains enabled and running.

## Service Management

Check services:

```bash
systemctl status nginx
systemctl status mariadb
systemctl status php8.3-fpm
systemctl status cron
```

Restart services:

```bash
systemctl restart nginx
systemctl restart mariadb
systemctl restart php8.3-fpm
systemctl restart cron
```

The exact PHP-FPM service name depends on the PHP version installed by the system.

## Configuration and Data Paths

| Path | Purpose |
|---|---|
| `/var/www/mailwizz/` | MailWizz application |
| `/root/.mailwizz-credentials` | Database credentials |
| `/etc/nginx/sites-available/mailwizz.conf` | Nginx configuration |
| `/etc/nginx/sites-enabled/mailwizz.conf` | Enabled Nginx site |
| `/etc/php/<VERSION>/fpm/conf.d/99-mailwizz.ini` | PHP configuration |
| `/var/lib/mysql/` | MariaDB database storage |
| `/var/log/nginx/` | Nginx logs |
| `/var/www/mailwizz/apps/common/runtime/` | Application runtime data |
| `/var/www/mailwizz/frontend/assets/files/` | Frontend uploaded files |
| `/var/www/mailwizz/customer/assets/files/` | Customer uploaded files |

## Updating MailWizz

The installer supports rerunning against an existing installation.

When an existing application directory is detected, it attempts to update application files while preserving:

- `apps/common/config/main-custom.php`
- `apps/common/config/main-*.php`
- `frontend/assets/files`
- `customer/assets/files`
- The existing application directory and configuration.

The script uses the update package from the downloaded ZIP when an existing installation is detected.

Before updating:

1. Back up the MailWizz database.
2. Back up the complete application directory.
3. Download the correct MailWizz package.
4. Verify compatibility with your installed MailWizz version.
5. Run the installer with the intended version.
6. Test the application and background jobs.

Do not treat an application-file update as a substitute for following the official MailWizz upgrade instructions.

## Security Considerations

Before production use:

1. Configure HTTPS using a trusted TLS certificate.
2. Restrict access to the administration panel where appropriate.
3. Protect `/root/.mailwizz-credentials`.
4. Back up the database and uploaded files regularly.
5. Keep Ubuntu, Nginx, PHP and MariaDB updated.
6. Review PHP and Nginx configuration for your expected workload.
7. Remove the web installer directory after completing installation.
8. Do not expose database credentials or configuration files.
9. Monitor disk usage, database growth, cron execution and application logs.
10. Configure MailWizz sending infrastructure separately and test deliverability.

**Important:** This script installs the MailWizz application. It does not automatically configure MailWizz SMTP delivery, sending domains, bounce processing, feedback loops, tracking domains or email campaign policies.

## Important Notes

- The script targets Ubuntu 24.04.
- MailWizz must be purchased separately.
- The application ZIP must be downloaded manually from CodeCanyon.
- The script installs Nginx, PHP-FPM and MariaDB directly on the server.
- The default HTTP port is 8080.
- The installer creates or reuses the database credentials.
- The cron job runs as `www-data` every minute.
- Rerunning the installer can update application files. Back up before doing so.
- HTTPS must be configured separately.

## Disclaimer

This project automates application deployment. It does not provide the MailWizz commercial software or a license.

Users must obtain MailWizz through the official vendor and comply with its licensing terms.

Review the installer and generated configurations before using them in production.

---

## GitHub Repository Structure

Recommended structure:

```text
mailstack-installer/
│
├── mailstack.sh
├── install-mailwizz.sh
├── README.md
├── LICENSE
└── .gitignore
```

## Upload to GitHub

Create a new repository:

```text
mailstack-installer
```

Then run these commands in PowerShell from your local project folder:

```powershell
git init
git add .
git commit -m "Initial release: Mailstack and MailWizz installers"
git branch -M main
git remote add origin https://github.com/YOUR_USERNAME/mailstack-installer.git
git push -u origin main
```

## Disclaimer

This project is provided for educational, testing and infrastructure automation purposes.

Review the scripts and their generated configurations before running them on a production server. The author is not responsible for data loss, service interruption, misconfiguration, email delivery issues or security incidents resulting from their use.

## License

Choose and add an appropriate open-source license before publishing. Do not assume that every third-party component installed by these scripts has the same license as this repository.
