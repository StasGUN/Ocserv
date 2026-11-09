#!/usr/bin/env bash
#===============================================================================
#  install-ocserv-1.6.0.sh
#
#  Build and install OpenConnect VPN Server (ocserv) 1.6.0 from source
#  for Ubuntu 20.04/22.04/24.04 and Debian 11/12.
#
#  The script performs:
#    1. Operating system update
#    2. Setting the host domain name
#    3. Installing UFW and opening ports TCP 22, 80, 443 (+ UDP 443 for DTLS)
#    4. Building and installing ocserv 1.6.0 with all dependencies,
#       copying the default configuration to ocserv.conf.back
#    5. Configuring ocserv.conf: DNS 8.8.8.8 / 1.1.1.1, the address space
#       is requested from the user (e.g. 192.168.111.0 255.255.255.0);
#       if left empty, the default 172.16.28.0 255.255.255.0 is used
#    6. Configuring NAT (MASQUERADE) for all VPN users
#    7. Creating a user and password for the connection
#
#  Run:  sudo bash install-ocserv-1.6.0.sh
#  Log:  /var/log/ocserv-install-<date>.log
#===============================================================================

#--- Interpreter guard (POSIX-compatible, must stay before any bash-only syntax)
# Running this file with `sh`/`dash` causes: syntax error near unexpected token '('
# because the script uses bash features ([[ ]], arrays, <<<). Re-exec under bash.
if [ -z "${BASH_VERSION:-}" ]; then
    if command -v bash >/dev/null 2>&1; then
        echo "[INFO] Started with a non-bash shell - restarting under bash..." >&2
        exec bash "$0" "$@"
    else
        echo "[FAIL] bash is required. Install it with: apt-get install -y bash" >&2
        exit 1
    fi
fi

#--- CRLF notice ---------------------------------------------------------------
# If this file was saved on Windows (CRLF line endings), the shell fails with
# errors like: $'\r': command not found / syntax error near unexpected token.
# In that case convert the file first:   sed -i 's/\r$//' install-ocserv-1.6.0.sh

set -Eeuo pipefail

#----------------------------- Constants --------------------------------------
OCSERV_VERSION="1.6.0"
OCSERV_URL="https://www.infradead.org/ocserv/download/ocserv-${OCSERV_VERSION}.tar.xz"
SRC_DIR="/usr/local/src"
CONF_DIR="/etc/ocserv"
CONF_FILE="${CONF_DIR}/ocserv.conf"
PASSWD_FILE="${CONF_DIR}/ocpasswd"
CERT_DIR="${CONF_DIR}/ssl"
LOG_FILE="/var/log/ocserv-install-$(date +%Y%m%d-%H%M%S).log"

# Output colors
RED='\033[0;31m';  GREEN='\033[0;32m';  YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m';   NC='\033[0m'

#----------------------------- Helper functions --------------------------------
step()  { echo -e "\n${BLUE}==================================================================${NC}"
          echo -e "${BLUE}  STEP $1: $2${NC}"
          echo -e "${BLUE}==================================================================${NC}"; }
info()  { echo -e "${CYAN}  [INFO]${NC} $*"; }
ok()    { echo -e "${GREEN}  [ OK ]${NC} $*"; }
warn()  { echo -e "${YELLOW}  [WARN]${NC} $*"; }
fail()  { echo -e "${RED}  [FAIL]${NC} $*"; }

# Global trap for unhandled errors
on_error() {
    local rc=$1 line=$2 cmd=$3
    echo
    fail "Script terminated with an error!"
    fail "  Exit code : ${rc}"
    fail "  Line      : ${line}"
    fail "  Command   : ${cmd}"
    if [[ -s "$LOG_FILE" ]]; then
        echo -e "${RED}  Last 30 lines of the log (${LOG_FILE}):${NC}"
        tail -n 30 "$LOG_FILE" | sed 's/^/      /'
    fi
    echo -e "${YELLOW}  Full installation log: ${LOG_FILE}${NC}"
    exit "$rc"
}
trap 'on_error $? $LINENO "$BASH_COMMAND"' ERR

# run "description" command [args...]
# Shows progress, writes output to the log, prints details on failure.
run() {
    local desc="$1"; shift
    printf "  %-58s" "-> ${desc} ..."
    echo -e "\n\$ $*" >>"$LOG_FILE"
    if "$@" >>"$LOG_FILE" 2>&1; then
        echo -e "${GREEN}[OK]${NC}"
    else
        local rc=$?
        echo -e "${RED}[ERROR, code ${rc}]${NC}"
        fail "Command failed: $*"
        echo -e "${RED}  Last 30 lines of the command output:${NC}"
        tail -n 30 "$LOG_FILE" | sed 's/^/      /'
        echo -e "${YELLOW}  Full log: ${LOG_FILE}${NC}"
        exit "$rc"
    fi
}

# IPv4 address validation
valid_ip() {
    local ip=$1 o
    [[ $ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    IFS='.' read -r -a o <<<"$ip"
    for i in "${o[@]}"; do (( i <= 255 )) || return 1; done
    return 0
}

# Convert a netmask (255.255.255.0) to CIDR (24) with contiguity check
mask2cidr() {
    local mask=$1 bin="" octet
    IFS='.' read -r -a octet <<<"$mask"
    for o in "${octet[@]}"; do
        case $o in
            255) bin+="11111111";; 254) bin+="11111110";; 252) bin+="11111100";;
            248) bin+="11111000";; 240) bin+="11110000";; 224) bin+="11100000";;
            192) bin+="11000000";; 128) bin+="10000000";; 0) bin+="00000000";;
            *) return 1;;
        esac
    done
    # A valid mask is contiguous ones followed by zeros (rejects 255.0.255.0 etc.)
    [[ "$bin" =~ ^1*0*$ ]] || return 1
    echo "${bin//0/}" | awk '{print length}'
}

#----------------------------- Preliminary checks ------------------------------
clear || true
echo -e "${GREEN}"
echo "  ==============================================================="
echo "   OpenConnect VPN Server (ocserv) ${OCSERV_VERSION} Installer"
echo "   for Ubuntu / Debian"
echo "  ==============================================================="
echo -e "${NC}"

touch "$LOG_FILE"
info "Installation log: ${LOG_FILE}"

if [[ $EUID -ne 0 ]]; then
    fail "This script must be run as root. Use: sudo bash $0"
    exit 1
fi

if [[ ! -f /etc/debian_version ]]; then
    fail "Only Ubuntu and Debian are supported (/etc/debian_version not found)."
    exit 1
fi
ok "Detected system: $(. /etc/os-release && echo "$PRETTY_NAME")"

EXT_IF=$(ip -4 route show default | awk '{print $5; exit}')
EXT_IP=$(ip -4 addr show "$EXT_IF" 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | head -n1)
if [[ -z "${EXT_IF}" ]]; then
    fail "Could not determine the external network interface (default route)."
    exit 1
fi
ok "External interface: ${EXT_IF} (IP: ${EXT_IP:-unknown})"

#----------------------------- User input --------------------------------------
echo
echo -e "${YELLOW}--- Installation parameters ---------------------------------------${NC}"

# Host domain name
while true; do
    read -rp "  Enter the server domain name (FQDN, e.g. vpn.example.com): " HOST_FQDN
    if [[ "$HOST_FQDN" =~ ^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$ && "$HOST_FQDN" == *.* ]]; then
        break
    fi
    warn "Invalid domain name, please try again."
done

# VPN address space (Enter — default 172.16.28.0 255.255.255.0)
DEFAULT_NET="172.16.28.0"
DEFAULT_MASK="255.255.255.0"
while true; do
    read -rp "  Enter the VPN address space (Enter — default ${DEFAULT_NET} ${DEFAULT_MASK}): " VPN_NET VPN_MASK
    if [[ -z "${VPN_NET:-}" ]]; then
        VPN_NET="$DEFAULT_NET"
        VPN_MASK="$DEFAULT_MASK"
        info "No address space entered — using the default: ${VPN_NET} ${VPN_MASK}"
    fi
    if ! valid_ip "${VPN_NET:-}"; then warn "Invalid network address: '${VPN_NET:-empty}'"; continue; fi
    if ! valid_ip "${VPN_MASK:-}"; then warn "Invalid netmask: '${VPN_MASK:-empty}'"; continue; fi
    if ! VPN_CIDR=$(mask2cidr "$VPN_MASK"); then warn "Mask '$VPN_MASK' is not a valid network mask."; continue; fi
    break
done
ok "VPN network: ${VPN_NET}/${VPN_CIDR} (mask ${VPN_MASK})"

# VPN user
while true; do
    read -rp "  Enter the VPN username: " VPN_USER
    [[ "$VPN_USER" =~ ^[a-zA-Z0-9_.-]+$ ]] && break
    warn "The username may only contain letters, digits, '_', '.', '-'."
done
while true; do
    read -rsp "  Enter the password for user ${VPN_USER}: " VPN_PASS; echo
    read -rsp "  Repeat the password: " VPN_PASS2; echo
    [[ -n "$VPN_PASS" && "$VPN_PASS" == "$VPN_PASS2" ]] && break
    warn "Passwords do not match or are empty. Please try again."
done

# Certificate type
echo "  Choose the TLS certificate type:"
echo "    1) Let's Encrypt (${HOST_FQDN} must point to this server)"
echo "    2) Self-signed (the client will show a trust warning)"
read -rp "  Your choice [1/2] (default 2): " CERT_CHOICE
CERT_CHOICE=${CERT_CHOICE:-2}
LE_EMAIL=""
if [[ "$CERT_CHOICE" == "1" ]]; then
    read -rp "  E-mail for Let's Encrypt (Enter — no e-mail): " LE_EMAIL
fi

#=========================== STEP 1: OS update =================================
step 1 "Updating the operating system"
export DEBIAN_FRONTEND=noninteractive
run "Refreshing the package lists (apt-get update)"  apt-get update -y
run "Upgrading installed packages (upgrade)"         apt-get -o Dpkg::Options::="--force-confold" upgrade -y
ok "System updated."

#=========================== STEP 2: Hostname ==================================
step 2 "Setting the host domain name"
run "Setting hostname '${HOST_FQDN}'" hostnamectl set-hostname "$HOST_FQDN"
SHORT_HOST="${HOST_FQDN%%.*}"
if grep -qE "^127\.0\.1\.1" /etc/hosts; then
    run "Updating the entry in /etc/hosts" sed -i "s/^127\.0\.1\.1.*/127.0.1.1 ${HOST_FQDN} ${SHORT_HOST}/" /etc/hosts
else
    echo "127.0.1.1 ${HOST_FQDN} ${SHORT_HOST}" >> /etc/hosts
    ok "Entry added to /etc/hosts"
fi
ok "Hostname set: $(hostname -f 2>/dev/null || hostname)"

#=========================== STEP 3: UFW and ports =============================
step 3 "Installing UFW and opening ports TCP 22, 80, 443"
run "Installing the ufw package"        apt-get install -y ufw
run "Allowing port TCP 22 (SSH)"        ufw allow 22/tcp
run "Allowing port TCP 80"              ufw allow 80/tcp
run "Allowing port TCP 443"             ufw allow 443/tcp
run "Allowing port UDP 443 (DTLS for VPN speedup)" ufw allow 443/udp
run "Enabling UFW"                      ufw --force enable
ok "Firewall configured. Status:"
ufw status | sed 's/^/      /'

#=========================== STEP 4: Building ocserv ===========================
step 4 "Installing ocserv ${OCSERV_VERSION} with all dependencies"

info "Installing build dependencies..."
run "Installing build tools and libraries" apt-get install -y \
    build-essential pkg-config meson ninja-build gperf wget xz-utils \
    ca-certificates gnutls-bin libgnutls28-dev libev-dev libreadline-dev \
    libseccomp-dev libpam0g-dev liblz4-dev libnl-route-3-dev libkrb5-dev \
    liboath-dev libprotobuf-c-dev protobuf-c-compiler libwrap0-dev \
    iptables ipcalc

info "Downloading ocserv ${OCSERV_VERSION} source code..."
mkdir -p "$SRC_DIR"
cd "$SRC_DIR"
run "Downloading ${OCSERV_URL}" wget -q --show-progress -O "ocserv-${OCSERV_VERSION}.tar.xz" "$OCSERV_URL"
run "Extracting the archive" tar -xf "ocserv-${OCSERV_VERSION}.tar.xz"
cd "ocserv-${OCSERV_VERSION}"

info "Configuring the build with meson (details in the log)..."
run "Configuring (meson setup build)" \
    meson setup build --prefix=/usr --sysconfdir=/etc --buildtype=release
info "Compiling (this may take a few minutes)..."
run "Compiling (ninja -C build)" ninja -C build
run "Installing (ninja -C build install)" ninja -C build install
run "Refreshing the library cache (ldconfig)" ldconfig

# Verify the installation result
if ! command -v ocserv >/dev/null 2>&1; then
    fail "The ocserv binary was not found after installation. See the log: ${LOG_FILE}"
    exit 1
fi
ok "Installed: $(ocserv --version 2>&1 | head -n1)"

info "Copying the default configuration..."
mkdir -p "$CONF_DIR" "$CERT_DIR"
SAMPLE_CFG=$(find . -maxdepth 3 -name "sample.config" -o -maxdepth 3 -name "ocserv.conf" 2>/dev/null | head -n1)
if [[ -n "$SAMPLE_CFG" ]]; then
    run "Copying ${SAMPLE_CFG#./} -> ${CONF_DIR}/ocserv.conf.back" \
        cp "$SAMPLE_CFG" "${CONF_DIR}/ocserv.conf.back"
    ok "Backup of the default configuration: ${CONF_DIR}/ocserv.conf.back"
else
    warn "The default configuration file was not found in the sources — ocserv.conf.back was not created."
fi

# System user for ocserv
if ! id -u ocserv >/dev/null 2>&1; then
    run "Creating system user 'ocserv'" \
        useradd -r -M -d /var/lib/ocserv -s /usr/sbin/nologin ocserv
fi

#--------------------------- TLS certificates ----------------------------------
info "Obtaining a TLS certificate..."
SERVER_CERT="${CERT_DIR}/server-cert.pem"
SERVER_KEY="${CERT_DIR}/server-key.pem"

if [[ "$CERT_CHOICE" == "1" ]]; then
    run "Installing certbot" apt-get install -y certbot
    CB_ARGS=(certonly --standalone --non-interactive --agree-tos -d "$HOST_FQDN")
    if [[ -n "$LE_EMAIL" ]]; then CB_ARGS+=(-m "$LE_EMAIL"); else CB_ARGS+=(--register-unsafely-without-email); fi
    if certbot "${CB_ARGS[@]}" >>"$LOG_FILE" 2>&1; then
        SERVER_CERT="/etc/letsencrypt/live/${HOST_FQDN}/fullchain.pem"
        SERVER_KEY="/etc/letsencrypt/live/${HOST_FQDN}/privkey.pem"
        ok "Let's Encrypt certificate obtained for ${HOST_FQDN}"
        # Automatically restart ocserv when the certificate is renewed
        mkdir -p /etc/letsencrypt/renewal-hooks/deploy
        cat > /etc/letsencrypt/renewal-hooks/deploy/restart-ocserv.sh <<'HOOK'
#!/bin/sh
systemctl restart ocserv
HOOK
        chmod +x /etc/letsencrypt/renewal-hooks/deploy/restart-ocserv.sh
    else
        warn "Failed to obtain a Let's Encrypt certificate (check the DNS record for ${HOST_FQDN})."
        warn "Details in the log: ${LOG_FILE}. A self-signed certificate will be created instead."
        CERT_CHOICE=2
    fi
fi

if [[ "$CERT_CHOICE" != "1" ]]; then
    cat > "${CERT_DIR}/server.tmpl" <<EOF
cn = "${HOST_FQDN}"
organization = "OpenConnect VPN"
expiration_days = 3650
signing_key
encryption_key
tls_www_server
EOF
    run "Generating a private key" \
        certtool --generate-privkey --outfile "$SERVER_KEY"
    run "Generating a self-signed certificate" \
        certtool --generate-self-signed --load-privkey "$SERVER_KEY" \
                 --template "${CERT_DIR}/server.tmpl" --outfile "$SERVER_CERT"
    chmod 600 "$SERVER_KEY"
    ok "Self-signed certificate created (10 years): ${SERVER_CERT}"
fi

#=========================== STEP 5: ocserv configuration ======================
step 5 "Configuring ${CONF_FILE} (DNS 8.8.8.8 / 1.1.1.1, network ${VPN_NET}/${VPN_CIDR})"

cat > "$CONF_FILE" <<EOF
# =============================================================
#  ocserv.conf — generated by the installation script $(date '+%Y-%m-%d %H:%M')
#  The default configuration is saved in: ${CONF_DIR}/ocserv.conf.back
# =============================================================

# Authentication against a local password file
auth = "plain[passwd=${PASSWD_FILE}]"

# Ports
tcp-port = 443
udp-port = 443

# Run workers as an unprivileged user
run-as-user = ocserv
run-as-group = ocserv

socket-file = /run/ocserv/ocserv.sock
pid-file = /run/ocserv/ocserv.pid
use-occtl = true
isolate-workers = true

# TLS certificates
server-cert = ${SERVER_CERT}
server-key = ${SERVER_KEY}

# Limits and timeouts
max-clients = 128
max-same-clients = 2
rate-limit-ms = 100
server-stats-reset-time = 604800
keepalive = 32400
dpd = 90
mobile-dpd = 1800
switch-to-tcp-timeout = 25
try-mtu-discovery = true
auth-timeout = 240
min-reauth-time = 300
max-ban-score = 80
ban-reset-time = 1200
cookie-timeout = 300
deny-roaming = false
rekey-time = 172800
rekey-method = ssl

tls-priorities = "NORMAL:%SERVER_PRECEDENCE:%COMPAT:-VERS-SSL3.0:-VERS-TLS1.0:-VERS-TLS1.1"

# Cisco AnyConnect client compatibility
cisco-client-compat = true
dtls-legacy = true
client-bypass-protocol = false

# Network parameters
device = vpns
predictable-ips = true
default-domain = ${HOST_FQDN}

# VPN address space (set during installation)
ipv4-network = ${VPN_NET}
ipv4-netmask = ${VPN_MASK}

# DNS servers pushed to clients
dns = 8.8.8.8
dns = 1.1.1.1

# No routes defined -> all client traffic goes through the VPN
ping-leases = false
EOF
ok "Configuration file created: ${CONF_FILE}"

info "Creating the ocserv.service systemd unit..."
cat > /etc/systemd/system/ocserv.service <<EOF
[Unit]
Description=OpenConnect SSL VPN server ${OCSERV_VERSION}
Documentation=man:ocserv(8)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/sbin/ocserv --foreground --config ${CONF_FILE}
ExecReload=/bin/kill -HUP \$MAINPID
RuntimeDirectory=ocserv
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
run "Reloading the systemd configuration" systemctl daemon-reload
ok "Unit /etc/systemd/system/ocserv.service created."

#=========================== STEP 6: NAT =======================================
step 6 "Configuring NAT for all VPN users"

# 1) Enable packet forwarding
cat > /etc/sysctl.d/99-ocserv-forward.conf <<EOF
net.ipv4.ip_forward = 1
EOF
run "Enabling net.ipv4.ip_forward" sysctl -p /etc/sysctl.d/99-ocserv-forward.conf

# 2) UFW forwarding policy -> ACCEPT
run "Setting DEFAULT_FORWARD_POLICY=ACCEPT" \
    sed -i 's/^DEFAULT_FORWARD_POLICY=.*/DEFAULT_FORWARD_POLICY="ACCEPT"/' /etc/default/ufw

# 3) MASQUERADE rule in /etc/ufw/before.rules
if ! grep -q "OCSERV NAT" /etc/ufw/before.rules; then
    cp /etc/ufw/before.rules /etc/ufw/before.rules.back
    TMP_RULES=$(mktemp)
    cat > "$TMP_RULES" <<EOF
# OCSERV NAT — added by the ocserv installer $(date '+%Y-%m-%d')
*nat
:POSTROUTING ACCEPT [0:0]
-A POSTROUTING -s ${VPN_NET}/${VPN_CIDR} -o ${EXT_IF} -j MASQUERADE
COMMIT
# OCSERV NAT END

EOF
    cat /etc/ufw/before.rules >> "$TMP_RULES"
    mv "$TMP_RULES" /etc/ufw/before.rules
    ok "MASQUERADE rule added to /etc/ufw/before.rules (backup: before.rules.back)"
else
    warn "The NAT rule is already present in /etc/ufw/before.rules — skipping."
fi

# 4) Allow forwarding of traffic from the VPN network
run "Allowing routing from ${VPN_NET}/${VPN_CIDR}" \
    ufw route allow from "${VPN_NET}/${VPN_CIDR}"
run "Reloading UFW" ufw reload
ok "NAT configured: ${VPN_NET}/${VPN_CIDR} -> ${EXT_IF} (MASQUERADE)"

#=========================== STEP 7: VPN user ==================================
step 7 "Creating the VPN user and starting the service"

info "Creating user '${VPN_USER}' in ${PASSWD_FILE}..."
if printf '%s\n%s\n' "$VPN_PASS" "$VPN_PASS" | ocpasswd -c "$PASSWD_FILE" "$VPN_USER" >>"$LOG_FILE" 2>&1; then
    chmod 600 "$PASSWD_FILE"
    ok "User '${VPN_USER}' created."
else
    fail "Failed to create the user. See the log: ${LOG_FILE}"
    exit 1
fi

run "Enabling ocserv autostart"  systemctl enable ocserv
run "Starting the ocserv service" systemctl restart ocserv
sleep 2

if systemctl is-active --quiet ocserv; then
    ok "The ocserv service is up and running."
else
    fail "The ocserv service FAILED to start!"
    fail "Diagnostics:"
    systemctl status ocserv --no-pager | sed 's/^/      /' || true
    journalctl -u ocserv -n 30 --no-pager | sed 's/^/      /' || true
    exit 1
fi

#=========================== Summary ===========================================
echo
echo -e "${GREEN}==================================================================${NC}"
echo -e "${GREEN}  INSTALLATION COMPLETED SUCCESSFULLY${NC}"
echo -e "${GREEN}==================================================================${NC}"
echo -e "  Server          : ${HOST_FQDN} (${EXT_IP:-server IP})"
echo -e "  Port            : 443 (TCP + UDP/DTLS)"
echo -e "  ocserv version  : $(ocserv --version 2>&1 | head -n1)"
echo -e "  VPN network     : ${VPN_NET} ${VPN_MASK}"
echo -e "  Client DNS      : 8.8.8.8, 1.1.1.1"
echo -e "  NAT             : ${VPN_NET}/${VPN_CIDR} -> ${EXT_IF}"
echo -e "  User            : ${VPN_USER}"
echo -e "  Configuration   : ${CONF_FILE}"
echo -e "  Default backup  : ${CONF_DIR}/ocserv.conf.back"
echo -e "  Install log     : ${LOG_FILE}"
echo
echo -e "  Connecting (clients): Cisco AnyConnect / Cisco Secure Client /"
echo -e "  OpenConnect — server address: ${HOST_FQDN}:443"
echo
echo -e "  Useful commands:"
echo -e "    occtl show users                          — active connections"
echo -e "    ocpasswd -c ${PASSWD_FILE} <name>   — add a user"
echo -e "    ocpasswd -c ${PASSWD_FILE} -d <name> — delete a user"
echo -e "    systemctl status ocserv                   — service status"
echo -e "    journalctl -u ocserv -f                   — live journal"
echo
exit 0
