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
