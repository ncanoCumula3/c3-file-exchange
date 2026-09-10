# Real SFTP, on a VM

Render cannot do this. Its web services carry HTTP and HTTPS on one public port and
nothing else, so port 22 is unreachable from the internet. Real SFTP needs a host
that gives you raw TCP, which means a VM.

This builds one on Google Compute Engine: e2-micro on Debian 12, inside Google's
always free tier, with a reserved static IP so the counterparty's host entry never
changes. A static IP is free while attached to a running instance.

## Run it

```bash
gcloud auth login                      # once, interactive
gcloud config set project <project-id>
cd gce
ADMIN_PW='...' BM101_PW='...' ./provision.sh
HOST=<ip> ADMIN_PW='...' BM101_PW='...' ./test_sftp.sh
```

`provision.sh` is idempotent. Re-running it will not create a second VM, a second
address or a second firewall rule.

## What the counterparty gets

```
host      <static ip>
port      22
protocol  SFTP
user      bm101
folders   /censusfiles   upload here
          /results       download here, read only
```

`admin` has the same host and full access to both folders.

## The three things that break a chrooted SFTP setup

Each of these fails as a closed connection with no useful message on the client, and
the reason only in `/var/log/auth.log` on the server.

**The chroot directory must be root owned and not group or world writable.** OpenSSH
refuses otherwise and will not tell the client why. That is why `/srv/exchange` is
`root:root 0755` and the writable folders sit inside it rather than being the chroot.

**The Subsystem must be `internal-sftp`, not the `sftp-server` binary.** The binary
lives outside the jail and cannot be executed from inside it.

**Debian's `Include /etc/ssh/sshd_config.d/*.conf` is not on every release.** If it
is missing, the `Match Group` block is ignored in silence, the chroot never applies
and both accounts get a normal shell. `setup_sftp.sh` inserts the Include when it is
absent rather than assuming.

## Permissions

| Path                        | Owner      | Mode | admin | bm101 |
| --------------------------- | ---------- | ---- | ----- | ----- |
| `/srv/exchange`             | root:root  | 0755 | chroot| chroot|
| `/srv/exchange/censusfiles` | root:xchg  | 2770 | rw    | rw    |
| `/srv/exchange/results`     | root:xadm  | 2775 | rw    | read  |

bm101 reads `results` through the other bits. Only these two accounts exist in the
jail, so "other" is bm101 and nobody else. The setgid bit on both folders keeps the
group on uploaded files so admin can always act on what bm101 drops.

Accounts have `/usr/sbin/nologin` and `ForceCommand internal-sftp`, so neither can
get a shell. `test_sftp.sh` checks that, the chroot escape, and the read only rule.
