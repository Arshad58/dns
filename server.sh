#!/usr/bin/env bash
set -euo pipefail

# --- Configuration ---
DOMAIN="shuhari.local"
SUBNET="192.168.100.0/24"
REV_ZONE="100.168.192.in-addr.arpa"

DNS_HOST="deb3"
DNS_IP="192.168.100.53"

ROOTCA_IP="192.168.100.51"
SUBCA_IP="192.168.100.52"
DEB3_IP="192.168.100.53"

SERIAL="$(date +%Y%m%d)01"

if [[ $EUID -ne 0 ]]; then
    echo "Error: Run this script with sudo or as root." >&2
    exit 1
fi

echo "[1/6] Installing BIND9 and DNS utilities..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq bind9 bind9utils dnsutils

echo "[2/6] Configuring /etc/bind/named.conf.options..."
cat > /etc/bind/named.conf.options <<EOF
acl "trusted" {
    ${SUBNET};
    localhost;
    localnets;
};

options {
    directory "/var/cache/bind";

    recursion yes;
    allow-query { trusted; };
    allow-recursion { trusted; };

    forwarders {
        8.8.8.8;
        1.1.1.1;
    };

    dnssec-validation auto;
    listen-on { any; };
    listen-on-v6 { none; };
};
EOF

echo "[3/6] Configuring /etc/bind/named.conf.local..."
cat > /etc/bind/named.conf.local <<EOF
zone "${DOMAIN}" {
    type master;
    file "/etc/bind/db.${DOMAIN}";
};

zone "${REV_ZONE}" {
    type master;
    file "/etc/bind/db.192.168.100";
};
EOF

echo "[4/6] Creating forward and reverse zone files..."
cat > "/etc/bind/db.${DOMAIN}" <<EOF
\$TTL    604800
@       IN      SOA     ${DNS_HOST}.${DOMAIN}. admin.${DOMAIN}. (
                              ${SERIAL}  ; Serial
                              604800     ; Refresh
                              86400      ; Retry
                              2419200    ; Expire
                              604800 )   ; Negative Cache TTL
;
@       IN      NS      ${DNS_HOST}.${DOMAIN}.

rootca  IN      A       ${ROOTCA_IP}
subca   IN      A       ${SUBCA_IP}
deb3    IN      A       ${DEB3_IP}
www     IN      CNAME   deb3.${DOMAIN}.
EOF

cat > /etc/bind/db.192.168.100 <<EOF
\$TTL    604800
@       IN      SOA     ${DNS_HOST}.${DOMAIN}. admin.${DOMAIN}. (
                              ${SERIAL}  ; Serial
                              604800     ; Refresh
                              86400      ; Retry
                              2419200    ; Expire
                              604800 )   ; Negative Cache TTL
;
@       IN      NS      ${DNS_HOST}.${DOMAIN}.

${ROOTCA_IP##*.}      IN      PTR     rootca.${DOMAIN}.
${SUBCA_IP##*.}      IN      PTR     subca.${DOMAIN}.
${DEB3_IP##*.}      IN      PTR     deb3.${DOMAIN}.
EOF

chown root:bind "/etc/bind/db.${DOMAIN}" /etc/bind/db.192.168.100
chmod 644 "/etc/bind/db.${DOMAIN}" /etc/bind/db.192.168.100

echo "[5/6] Validating BIND9 config and starting service..."
named-checkconf
named-checkzone "${DOMAIN}" "/etc/bind/db.${DOMAIN}"
named-checkzone "${REV_ZONE}" /etc/bind/db.192.168.100

systemctl enable --now named
systemctl restart named

if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    ufw allow 53 >/dev/null
    echo "Opened port 53 in UFW."
fi

echo "[6/6] Configuring local DNS resolver and search domain..."
if systemctl is-active --quiet NetworkManager; then
    ACTIVE_CON="$(nmcli -t -f NAME,TYPE con show --active | awk -F: '$2 ~ /ethernet|wifi/ {print $1; exit}')"
    if [[ -n "${ACTIVE_CON}" ]]; then
        nmcli con mod "${ACTIVE_CON}" ipv4.dns "${DNS_IP}"
        nmcli con mod "${ACTIVE_CON}" ipv4.dns-search "${DOMAIN}"
        nmcli con mod "${ACTIVE_CON}" ipv4.ignore-auto-dns yes
        nmcli con up "${ACTIVE_CON}" >/dev/null
    fi
elif systemctl is-active --quiet systemd-resolved; then
    mkdir -p /etc/systemd/resolved.conf.d
    cat > /etc/systemd/resolved.conf.d/shuhari.conf <<EOF
[Resolve]
DNS=${DNS_IP}
Domains=${DOMAIN}
EOF
    systemctl restart systemd-resolved
else
    cat > /etc/resolv.conf <<EOF
search ${DOMAIN}
nameserver ${DNS_IP}
EOF
fi

# Prevent mDNS from hijacking .local lookups for ping/curl
if grep -q "mdns4_minimal \[NOTFOUND=return\]" /etc/nsswitch.conf; then
    sed -i.bak 's/mdns4_minimal \[NOTFOUND=return\] //g' /etc/nsswitch.conf
fi

echo ""
echo "=== Verifying Forward Lookups ==="
for host in \
    "rootca.${DOMAIN}" "subca.${DOMAIN}" "deb3.${DOMAIN}" "www.${DOMAIN}" \
    rootca subca deb3 www; do
    echo "--- nslookup ${host} ---"
    nslookup "${host}"
done

echo "=== Verifying Reverse Lookups ==="
for ip in "${ROOTCA_IP}" "${SUBCA_IP}" "${DEB3_IP}"; do
    echo "--- nslookup ${ip} ---"
    nslookup "${ip}"
done

echo "DNS server setup complete."