#!/usr/bin/env bash
# Sets up a VPS (Debian / Ubuntu) to host the lobby server for players over the
# internet: WireGuard, the server as a systemd service on the VPN, and one
# WireGuard config (with a QR code) per phone. See the README, "Playing remotely".
#
#   sudo ./vps/wireguard.sh setup [player...]   install everything (and add players)
#   sudo ./vps/wireguard.sh add <player>        one more phone: prints its QR code
#   sudo ./vps/wireguard.sh qr <player>         show a phone's QR code again
#   sudo ./vps/wireguard.sh list                the phones and their VPN IPs
#
# Settings, as environment variables:
#   ENDPOINT   the VPS's public IP or name (default: asked to api.ipify.org)
#   WG_PORT    WireGuard's UDP port (default 51820)
#   SERVER_NAME the name the app shows for the server (default: the VPS's name)
#
# Each phone gets a full tunnel (AllowedIPs 0.0.0.0/0): while it's connected, all
# its traffic goes through the VPS. That way the game reports the phone's VPN IP,
# which also makes its player ID unique.
set -euo pipefail

WG_IF=wg0
NET=10.8.0
SERVER_IP=$NET.1
WG_PORT=${WG_PORT:-51820}
WG_DIR=${WG_DIR:-/etc/wireguard}
PHONES_DIR=$WG_DIR/nfsmw-phones
SERVICE=nfsmw-server
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

die() { echo "error: $*" >&2; exit 1; }

need_root() {
    [ "$(id -u)" -eq 0 ] || die "run it with sudo"
}

# The network interface that leads to the internet (eth0, ens3...).
wan_if() {
    ip -4 route get 1.1.1.1 | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}'
}

endpoint() {
    if [ -n "${ENDPOINT:-}" ]; then
        echo "$ENDPOINT"
        return
    fi
    local ip
    ip=$(curl -fsS --max-time 5 https://api.ipify.org || true)
    [ -n "$ip" ] || die "can't find the VPS's public IP: run it again with ENDPOINT=<public IP>"
    echo "$ip"
}

install_packages() {
    echo "== Installing WireGuard, qrencode and Python"
    apt-get update -q
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q wireguard qrencode python3 iptables curl
}

setup_wireguard() {
    [ -f "$WG_DIR/$WG_IF.conf" ] && { echo "== $WG_DIR/$WG_IF.conf already exists: kept"; return; }
    echo "== Configuring WireGuard ($WG_IF, $SERVER_IP/24, UDP $WG_PORT)"
    local wan key
    wan=$(wan_if)
    [ -n "$wan" ] || die "can't find the internet interface"
    umask 077
    mkdir -p "$PHONES_DIR"
    key=$(wg genkey)
    echo "$key" | wg pubkey > "$WG_DIR/server.pub"
    # FORWARD: phone to phone (the race) and phone to internet. MASQUERADE: the
    # phones' internet traffic leaves with the VPS's IP.
    cat > "$WG_DIR/$WG_IF.conf" <<EOF
[Interface]
Address = $SERVER_IP/24
ListenPort = $WG_PORT
PrivateKey = $key
PostUp = iptables -A FORWARD -i %i -j ACCEPT; iptables -A FORWARD -o %i -j ACCEPT; iptables -t nat -A POSTROUTING -s $NET.0/24 -o $wan -j MASQUERADE
PostDown = iptables -D FORWARD -i %i -j ACCEPT; iptables -D FORWARD -o %i -j ACCEPT; iptables -t nat -D POSTROUTING -s $NET.0/24 -o $wan -j MASQUERADE
EOF
    echo "net.ipv4.ip_forward = 1" > /etc/sysctl.d/99-nfsmw.conf
    sysctl -q -p /etc/sysctl.d/99-nfsmw.conf
    systemctl enable --now "wg-quick@$WG_IF"
}

setup_firewall() {
    if command -v ufw > /dev/null && ufw status | grep -q "Status: active"; then
        echo "== ufw: WireGuard open to the internet, the server only on the VPN"
        ufw allow "$WG_PORT/udp"
        ufw allow in on "$WG_IF" to any port 30960,10901,10902 proto tcp
        ufw route allow in on "$WG_IF"
    else
        echo "== No active ufw. If your provider has its own firewall, open UDP $WG_PORT there."
    fi
}

setup_service() {
    echo "== Server as a service ($SERVICE), on $SERVER_IP"
    local name=${SERVER_NAME:-$(hostname)}
    cat > "/etc/systemd/system/$SERVICE.service" <<EOF
[Unit]
Description=NFSMW lobby server (EA) on the WireGuard VPN
After=network-online.target wg-quick@$WG_IF.service
Wants=wg-quick@$WG_IF.service

[Service]
WorkingDirectory=$REPO
ExecStart=/usr/bin/python3 -u $REPO/ea_server.py --ip $SERVER_IP --name "$name"
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable --now "$SERVICE"
}

next_ip() {
    local n=2
    while grep -q "AllowedIPs = $NET.$n/32" "$WG_DIR/$WG_IF.conf"; do
        n=$((n + 1))
    done
    [ "$n" -lt 255 ] || die "no free VPN IPs left"
    echo "$NET.$n"
}

add_phone() {
    local name=$1
    [[ "$name" =~ ^[A-Za-z0-9_-]{1,32}$ ]] || die "player name: letters, numbers, - and _ only"
    [ -f "$WG_DIR/$WG_IF.conf" ] || die "run 'setup' first"
    [ -f "$PHONES_DIR/$name.conf" ] && die "$name already exists (see: qr $name)"
    local ip key pub end
    ip=$(next_ip)
    end=$(endpoint)
    umask 077
    key=$(wg genkey)
    pub=$(echo "$key" | wg pubkey)
    cat >> "$WG_DIR/$WG_IF.conf" <<EOF

[Peer]
# $name
PublicKey = $pub
AllowedIPs = $ip/32
EOF
    cat > "$PHONES_DIR/$name.conf" <<EOF
[Interface]
PrivateKey = $key
Address = $ip/32
DNS = 1.1.1.1

[Peer]
PublicKey = $(cat "$WG_DIR/server.pub")
Endpoint = $end:$WG_PORT
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 25
EOF
    wg set "$WG_IF" peer "$pub" allowed-ips "$ip/32"
    echo "== $name: VPN IP $ip"
    show_qr "$name"
}

show_qr() {
    local name=$1
    [ -f "$PHONES_DIR/$name.conf" ] || die "no player '$name' (see: list)"
    qrencode -t ansiutf8 < "$PHONES_DIR/$name.conf"
    echo "Scan it in the WireGuard app (+ > Scan from QR code), turn the tunnel on, and in"
    echo "NFSMW Recompiled add the server by hand: $SERVER_IP. Config file: $PHONES_DIR/$name.conf"
}

list_phones() {
    [ -f "$WG_DIR/$WG_IF.conf" ] || die "run 'setup' first"
    awk '/^# /{name=$2} /^AllowedIPs/{print name, $3}' "$WG_DIR/$WG_IF.conf"
}

cmd=${1:-}
shift || true
case "$cmd" in
    setup)
        need_root
        install_packages
        setup_wireguard
        setup_firewall
        setup_service
        for p in "$@"; do add_phone "$p"; done
        echo "== Done. Server log: journalctl -u $SERVICE -f"
        ;;
    add) need_root; [ $# -eq 1 ] || die "usage: add <player>"; add_phone "$1" ;;
    qr) need_root; [ $# -eq 1 ] || die "usage: qr <player>"; show_qr "$1" ;;
    list) need_root; list_phones ;;
    *) sed -n '2,19p' "$0"; exit 1 ;;
esac
