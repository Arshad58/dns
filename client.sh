#!/usr/bin/env bash
set -euo pipefail

DOMAIN="shuhari.local"
DNS_IP="192.168.100.53"

if [[ $EUID -ne 0 ]]; then
    echo "Error: Run this script with sudo or as root." >&2
    exit 1
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq dnsutils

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

if grep -q "mdns4_minimal \[NOTFOUND=return\]" /etc/nsswitch.conf; then
    sed -i.bak 's/mdns4_minimal \[NOTFOUND=return\] //g' /etc/nsswitch.conf
fi

echo "=== Verifying Client Lookups ==="
for host in \
    "rootca.${DOMAIN}" "subca.${DOMAIN}" "deb3.${DOMAIN}" "www.${DOMAIN}" \
    rootca subca deb3 www; do
    echo "--- nslookup ${host} ---"
    nslookup "${host}"
done