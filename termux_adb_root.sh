#!/data/data/com.termux/files/usr/bin/bash
# Termux ADB-over-TCP + Root Bridge (Ho tro UGPhone / Cloud Phone xuyen NAT + LAN/Tailscale)
# Usage:
#   bash ~/adb_root.sh           # Mac dinh: Bat ADB + Tunnel xuyen NAT (dung cho UGPhone)
#   bash ~/adb_root.sh --lan     # Chi bat ADB port 5555 (dung khi chung Wi-Fi / Tailscale)
#   bash ~/adb_root.sh --stop    # Tat ADB TCP, quay ve USB thuong

set -u

MODE="ug"
PORT="5555"

for arg in "$@"; do
    case "$arg" in
        --lan|lan)   MODE="lan" ;;
        --ug|ug)     MODE="ug" ;;
        --stop|stop) MODE="stop" ;;
        [0-9]*)      PORT="$arg" ;;
    esac
done

# 1. Tim binary su
SU_BIN=""
for p in "$(command -v su 2>/dev/null || true)" /system/bin/su /system/xbin/su /sbin/su /debug_ramdisk/su /su/bin/su; do
    if [ -n "$p" ] && [ -x "$p" ]; then
        SU_BIN="$p"
        break
    fi
done

if [ -z "$SU_BIN" ]; then
    echo "[LOI] Khong tim thay 'su'. Hay bat Root trong cai dat UGPhone / cap root cho Termux."
    exit 1
fi

run_su() {
    "$SU_BIN" -c "$1"
}

if [ "$MODE" = "stop" ]; then
    echo "[*] Dang tat ADB qua mang..."
    run_su "setprop service.adb.tcp.port -1; stop adbd; sleep 0.5; start adbd"
    command -v termux-wake-unlock >/dev/null 2>&1 && termux-wake-unlock 2>/dev/null || true
    echo "[OK] Da tat ADB TCP."
    exit 0
fi

# 2. Kiem tra quyen ROOT
echo "[*] Kiem tra quyen ROOT..."
ROOT_ID="$(run_su "id -u" 2>/dev/null | tr -d '\r\n')"
if [ "$ROOT_ID" != "0" ]; then
    echo "[LOI] Chua co quyen ROOT (uid=$ROOT_ID). Hay cap quyen root cho Termux."
    exit 1
fi
echo "[OK] Da co quyen ROOT (uid=0)."

command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock 2>/dev/null || true

PORT_HEX="$(printf '%04X' "$PORT")"

is_port_listening() {
    run_su "grep -qi ':${PORT_HEX} ' /proc/net/tcp /proc/net/tcp6 2>/dev/null"
}

start_adbd_tcp() {
    run_su "
        settings put global adb_enabled 1 2>/dev/null || true
        setprop persist.adb.tcp.port $PORT 2>/dev/null || true
        setprop service.adb.tcp.port $PORT
        stop adbd
        sleep 0.5
        start adbd
    "
}

is_adbd_ok() {
    local cur_port pid
    cur_port="$(run_su "getprop service.adb.tcp.port" 2>/dev/null | tr -d '\r\n')"
    pid="$(run_su "pidof adbd || pgrep -x adbd" 2>/dev/null | tr -d '\r\n')"
    [ "$cur_port" = "$PORT" ] && [ -n "$pid" ] && is_port_listening
}

# 3. Khoi dong ADB TCP noi bo tren may
echo "[*] Dang mo adbd TCP tren port $PORT..."
start_adbd_tcp
sleep 1.5

if is_adbd_ok; then
    echo "[OK] adbd dang lang nghe chuan tren 127.0.0.1:$PORT!"
else
    echo "[!] Canh bao: adbd chua nghe port $PORT, thu khoi dong lai lan 2..."
    start_adbd_tcp
    sleep 2
    if is_adbd_ok; then
        echo "[OK] adbd da len port $PORT!"
    else
        echo "[LOI] adbd tren may nay khong mo duoc port $PORT. Kiem tra 'Gỡ lỗi USB (USB Debugging)' trong Tùy chọn nhà phát triển!"
        exit 1
    fi
fi

# Watchdog nen giu adbd luon song
WATCHDOG_PID=""
start_watchdog() {
    (
        while true; do
            sleep 10
            if ! is_adbd_ok; then
                start_adbd_tcp >/dev/null 2>&1
            fi
        done
    ) &
    WATCHDOG_PID=$!
}

cleanup() {
    echo ""
    echo "[*] Dang dung script..."
    [ -n "$WATCHDOG_PID" ] && kill "$WATCHDOG_PID" 2>/dev/null || true
    command -v termux-wake-unlock >/dev/null 2>&1 && termux-wake-unlock 2>/dev/null || true
    exit 0
}
trap cleanup INT TERM

start_watchdog

if [ "$MODE" = "lan" ]; then
    TS_IP="$(ip -4 addr show 2>/dev/null | awk '/inet 100\./{split($2,a,"/"); print a[1]; exit}')"
    if [ -z "$TS_IP" ]; then
        TS_IP="$(run_su "ip -4 addr show 2>/dev/null | awk '/inet 100\\./{split(\$2,a,\"/\"); print a[1]; exit}'" 2>/dev/null | tr -d '\r\n')"
    fi
    LAN_IP="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')"
    echo "========================================================"
    echo "  ADB ROOT (CHE DO LAN / TAILSCALE) DA SAN SANG"
    if [ -n "$TS_IP" ]; then
        echo "  [TAILSCALE - VINH VIEN] PC chay:"
        echo "      adb connect $TS_IP:$PORT"
    else
        echo "  [!] CHUA THAY TAILSCALE (100.x.x.x) TREN MAY NAY!"
        echo "  IP noi bo hien tai: ${LAN_IP:-KHONG_CO}:$PORT"
        echo "  -> Neu dung UGPhone, IP noi bo KHONG noi duoc qua PC."
        echo "  -> Hay bat app Tailscale tren ca UGPhone & PC,"
        echo "     HOAC chay bo co '--lan' de dung tunnel xuyen NAT!"
    fi
    echo "========================================================"
    wait "$WATCHDOG_PID"
    exit 0
fi

# 4. Che do UGPhone / Cloud Phone: Mo duong ham TCP xuyen NAT qua Pinggy (port 443)
if ! command -v ssh >/dev/null 2>&1; then
    echo "[*] Dang cai openssh cho Termux (dung mirror Cloudflare sieu nhanh)..."
    if [ -n "${PREFIX:-}" ] && [ -d "$PREFIX/etc/apt" ]; then
        echo "deb https://packages-cf.termux.dev/apt/termux-main stable main" > "$PREFIX/etc/apt/sources.list"
        DEBIAN_FRONTEND=noninteractive apt update -y >/dev/null 2>&1 || true
        DEBIAN_FRONTEND=noninteractive apt install -y -o Dpkg::Options::="--force-confold" openssh
    else
        pkg update -y >/dev/null 2>&1 || true
        pkg install -y openssh
    fi
fi

echo "========================================================"
echo "  CHE DO UGPHONE (XUYEN NAT QUA TUNNEL TCP)"
echo "========================================================"
echo "  1. Cho dong 'tcp://xxx.a.free.pinggy.link:PORT' hien ra."
echo "     (Neu hoi Password -> cu bam Enter de trong)"
echo "  2. Tren PC go:"
echo "       adb connect xxx.a.free.pinggy.link:PORT"
echo "  3. Tren man hinh UGPhone bam 'Cho phep' (Allow USB Debugging)."
echo "  4. Keo data root tu PC (chay trong CMD):"
echo "       adb -s HOST:PORT exec-out \"su -c 'tar -cf - /data/data/ten_app'\" > app.tar"
echo "========================================================"

while true; do
    echo "[$(date '+%H:%M:%S')] [*] Dang mo tunnel TCP -> 127.0.0.1:$PORT ..."
    ssh -p 443 \
        -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -o ServerAliveInterval=25 \
        -o ServerAliveCountMax=3 \
        -R0:127.0.0.1:"$PORT" tcp@a.pinggy.io
    echo "[$(date '+%H:%M:%S')] [!] Tunnel vua ngat, tu dong noi lai sau 3 giay... (Ctrl+C de thoat)"
    sleep 3
done
