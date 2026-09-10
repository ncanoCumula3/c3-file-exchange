#!/usr/bin/env bash
# Runs ON the VM. Turns a stock Debian box into a chrooted SFTP server with two
# folders and two accounts. Idempotent: re-running it is safe.
#
#   sudo ADMIN_PW=... BM101_PW=... bash setup_sftp.sh
#
# Layout, and every mode here matters:
#
#   /srv/exchange                 root:root  0755   the chroot. OpenSSH REFUSES to
#                                                   chroot into anything that is not
#                                                   root owned and not group or world
#                                                   writable, and the failure is a
#                                                   closed connection with the reason
#                                                   only in the server log.
#   /srv/exchange/censusfiles     root:xchg  2770   admin and bm101 both write
#   /srv/exchange/results         root:xadm  2775   admin writes, bm101 reads via
#                                                   the other bits. Only these two
#                                                   accounts exist in the jail, so
#                                                   "other" is bm101 and nobody else.
#
# The setgid bit on both keeps the group on anything uploaded, so a file dropped by
# bm101 stays readable and writable by admin.
set -euo pipefail

: "${ADMIN_PW:?set ADMIN_PW}"
: "${BM101_PW:?set BM101_PW}"
ADMIN_USER="${ADMIN_USER:-admin}"
BM101_USER="${BM101_USER:-bm101}"
ROOT=/srv/exchange

apt-get update -qq
apt-get install -y -qq openssh-server fail2ban >/dev/null

getent group xchg >/dev/null || groupadd xchg
getent group xadm >/dev/null || groupadd xadm

# No shell and no home of their own: these accounts exist to move files.
id "$ADMIN_USER" >/dev/null 2>&1 || useradd -M -d "$ROOT" -s /usr/sbin/nologin -G xchg,xadm "$ADMIN_USER"
id "$BM101_USER" >/dev/null 2>&1 || useradd -M -d "$ROOT" -s /usr/sbin/nologin -G xchg "$BM101_USER"
usermod -aG xchg,xadm "$ADMIN_USER"
usermod -aG xchg "$BM101_USER"
echo "$ADMIN_USER:$ADMIN_PW" | chpasswd
echo "$BM101_USER:$BM101_PW" | chpasswd

mkdir -p "$ROOT/censusfiles" "$ROOT/results"
chown root:root "$ROOT";               chmod 0755 "$ROOT"
chown root:xchg "$ROOT/censusfiles";   chmod 2770 "$ROOT/censusfiles"
chown root:xadm "$ROOT/results";       chmod 2775 "$ROOT/results"

# Default new files to group writable so admin can always act on a bm101 upload.
grep -q "^UMASK" /etc/login.defs && sed -i 's/^UMASK.*/UMASK 002/' /etc/login.defs || true

BLOCK=/etc/ssh/sshd_config.d/60-exchange.conf
mkdir -p /etc/ssh/sshd_config.d
cat > "$BLOCK" <<EOF
# Two folder file exchange. SFTP only, chrooted, no shell, no forwarding.
# The Subsystem line must point at internal-sftp, not the sftp-server binary,
# because the binary lives outside the chroot and cannot be executed from inside it.
Subsystem sftp internal-sftp -u 0002
PasswordAuthentication yes

Match Group xchg
    ChrootDirectory $ROOT
    ForceCommand internal-sftp -u 0002
    AllowTcpForwarding no
    X11Forwarding no
    PermitTunnel no
    PermitTTY no
EOF

# Debian ships an Include for sshd_config.d, but only on recent releases. If it is
# absent the Match block is silently ignored and every account gets a full shell.
grep -qE "^Include /etc/ssh/sshd_config.d/\*.conf" /etc/ssh/sshd_config \
  || sed -i "1i Include /etc/ssh/sshd_config.d/*.conf" /etc/ssh/sshd_config

sshd -t
systemctl restart ssh 2>/dev/null || systemctl restart sshd
systemctl enable ssh 2>/dev/null || systemctl enable sshd

cat > /etc/fail2ban/jail.d/sshd.local <<'EOF'
[sshd]
enabled = true
maxretry = 5
bantime = 1h
EOF
systemctl restart fail2ban || true

echo "---- verification ----"
echo "chroot:      $(stat -c '%U:%G %a' $ROOT)        (must be root:root 755)"
echo "censusfiles: $(stat -c '%U:%G %a' $ROOT/censusfiles)  (must be root:xchg 2770)"
echo "results:     $(stat -c '%U:%G %a' $ROOT/results)  (must be root:xadm 2775)"
echo "$ADMIN_USER groups: $(id -nG $ADMIN_USER)"
echo "$BM101_USER groups: $(id -nG $BM101_USER)"
sshd -T 2>/dev/null | grep -E "^(subsystem|passwordauthentication)" || true
echo "done"
