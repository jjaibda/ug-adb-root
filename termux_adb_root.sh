#!/data/data/com.termux/files/usr/bin/bash
# Termux ADB-over-TCP + Root Bridge (Auto-Smart + Tailscale Zero-Touch + Pinggy NAT)
# Usage:
#   bash ~/adb_root.sh                         # Auto: Co Tailscale dung vinh vien, chua co mo Pinggy
#   bash ~/adb_root.sh --tskey tskey-auth-XXX  # Zero-Touch: Tu cai & noi Tailscale vinh vien 24/7
#   bash ~/adb_root.sh --lan                   # Chi mo ADB port 5555 + Watchdog (LAN / Tailscale)
#   bash ~/adb_root.sh --ug                    # Ep mo Tunnel Pinggy xuyen NAT
#   bash ~/adb_root.sh --stop                  # Tat ADB TCP, quay ve USB thuong

set -u

MODE="auto"
PORT="5555"
TS_KEY="${TS_AUTHKEY:-}"
TS_HOST=""

while [ $# -gt 0 ]; do
    case "$1" in
        --lan|lan)     MODE="lan"; shift ;;
        --ug|ug)       MODE="ug"; shift ;;
        --auto|auto)   MODE="auto"; shift ;;
        --stop|stop)   MODE="stop"; shift ;;
        --tskey)       TS_KEY="${2:-}"; MODE="ts"; shift 2 ;;
        --tskey=*)     TS_KEY="${1#--tskey=}"; MODE="ts"; shift ;;
        --name)        TS_HOST="${2:-}"; shift 2 ;;
        --name=*)      TS_HOST="${1#--name=}"; shift ;;
        [0-9]*)        PORT="$1"; shift ;;
        *)             shift ;;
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
    local rc
    "$SU_BIN" -c "$1" </dev/null
    rc=$?
    stty sane opost onlcr 2>/dev/null || true
    return $rc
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

# Ham thiet lap mirror Cloudflare nhanh cho Termux apt
ensure_fast_apt() {
    if [ -n "${PREFIX:-}" ] && [ -d "$PREFIX/etc/apt" ]; then
        if ! grep -q "packages-cf.termux.dev" "$PREFIX/etc/apt/sources.list" 2>/dev/null; then
            echo "deb https://packages-cf.termux.dev/apt/termux-main stable main" > "$PREFIX/etc/apt/sources.list"
        fi
        DEBIAN_FRONTEND=noninteractive apt update -y >/dev/null 2>&1 || true
    fi
}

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

get_tailscale_ip() {
    local ip=""
    local ts_bin="/data/local/tmp/tailscale_bin/tailscale"
    ip="$(ip -4 addr show 2>/dev/null | awk '/inet 100\./{split($2,a,"/"); print a[1]; exit}')"
    if [ -z "$ip" ]; then
        ip="$(run_su "ip -4 addr show 2>/dev/null | awk '/inet 100\\./{split(\$2,a,\"/\"); print a[1]; exit}'" 2>/dev/null | tr -d '\r\n')"
    fi
    if [ -z "$ip" ]; then
        if [ -x "$ts_bin" ]; then
            ip="$(run_su "$ts_bin --socket=/data/local/tmp/tailscaled.sock ip -4 2>/dev/null | head -n 1" 2>/dev/null | tr -d '\r\n')"
        elif command -v tailscale >/dev/null 2>&1; then
            ip="$(run_su "tailscale --socket=/data/local/tmp/tailscaled.sock ip -4 2>/dev/null | head -n 1" 2>/dev/null | tr -d '\r\n')"
        fi
    fi
    echo "$ip"
}

# 3. Khoi dong ADB TCP noi bo tren may
echo "[*] Dang mo adbd TCP tren port $PORT..."
start_adbd_tcp
sleep 1.5

if is_adbd_ok; then
    echo "[OK] adbd dang lang nghe chuan tren port $PORT!"
else
    echo "[!] Thu khoi dong lai adbd lan 2..."
    start_adbd_tcp
    sleep 2
    if is_adbd_ok; then
        echo "[OK] adbd da len port $PORT!"
    else
        echo "[LOI] adbd khong mo duoc port $PORT. Hay bat 'Gỡ lỗi USB (USB Debugging)' trong Cai dat!"
        exit 1
    fi
fi

# 4. Neu co --tskey -> Tai binary tinh chinh chu Tailscale & bat Zero-Touch (vinh vien 24/7)
if [ "$MODE" = "ts" ] || [ -n "$TS_KEY" ]; then
    if [ -z "$TS_KEY" ]; then
        echo "[LOI] Thieu Auth Key! Dung: bash ~/adb_root.sh --tskey tskey-auth-XXXX"
        exit 1
    fi

    TS_DIR="/data/local/tmp/tailscale_bin"
    TSD_BIN="$TS_DIR/tailscaled"
    TS_BIN="$TS_DIR/tailscale"

    if ! run_su "[ -x '$TSD_BIN' ] && [ -x '$TS_BIN' ]"; then
        UNAME_M="$(uname -m 2>/dev/null || echo aarch64)"
        case "$UNAME_M" in
            aarch64|arm64)   TS_ARCH="arm64" ;;
            armv7*|armv8l|arm) TS_ARCH="arm" ;;
            x86_64|amd64)    TS_ARCH="amd64" ;;
            i*86)            TS_ARCH="386" ;;
            *)               TS_ARCH="arm64" ;;
        esac

        echo "[*] Dang tai binary Tailscale chinh chu ($TS_ARCH - khong can apt/pkg)..."
        TB_NAME="$(curl -fsSL "https://pkgs.tailscale.com/stable/?mode=json" 2>/dev/null | grep -o "tailscale_[0-9.]*_${TS_ARCH}\.tgz" | head -n 1)"
        [ -n "$TB_NAME" ] || TB_NAME="tailscale_1.106.6_${TS_ARCH}.tgz"
        TS_URL="https://pkgs.tailscale.com/stable/${TB_NAME}"
        TMP_TGZ="${TMPDIR:-$HOME}/ts_pkg.tgz"
        TMP_EXT="${TMPDIR:-$HOME}/ts_ext"

        rm -rf "$TMP_TGZ" "$TMP_EXT"
        mkdir -p "$TMP_EXT"
        if ! curl -fL --progress-bar "$TS_URL" -o "$TMP_TGZ"; then
            echo "[LOI] Khong tai duoc $TS_URL"
            exit 1
        fi
        tar -xzf "$TMP_TGZ" -C "$TMP_EXT" || {
            echo "[LOI] Khong giai nen duoc $TMP_TGZ"
            exit 1
        }

        SRC_TSD="$(find "$TMP_EXT" -type f -name tailscaled | head -n 1)"
        SRC_TS="$(find "$TMP_EXT" -type f -name tailscale | head -n 1)"
        if [ -z "$SRC_TSD" ] || [ -z "$SRC_TS" ]; then
            echo "[LOI] Khong tim thay binary tailscale/tailscaled sau khi giai nen."
            exit 1
        fi

        run_su "
            mkdir -p '$TS_DIR'
            cp '$SRC_TSD' '$TSD_BIN'
            cp '$SRC_TS' '$TS_BIN'
            chmod 755 '$TSD_BIN' '$TS_BIN'
        "
        rm -rf "$TMP_TGZ" "$TMP_EXT"
        echo "[OK] Da cai xong Tailscale static binary vao $TS_DIR!"
    fi

    if [ -z "$TS_HOST" ]; then
        MODEL="$(getprop ro.product.model 2>/dev/null | tr -cd 'a-zA-Z0-9' | tr '[:upper:]' '[:lower:]' | cut -c1-12)"
        RAND="$(cat /proc/sys/kernel/random/uuid 2>/dev/null | cut -c1-4 || date +%H%M)"
        TS_HOST="ug-${MODEL:-android}-${RAND}"
    fi

    TS_STATE="/data/local/tmp/tailscaled.state"
    TS_SOCK="/data/local/tmp/tailscaled.sock"
    TS_LOG="/data/local/tmp/tailscaled.log"

    echo "[*] Dang khoi dong tailscaled (hostname: $TS_HOST)..."
    run_su "
        pkill -x tailscaled 2>/dev/null || true
        sleep 0.5
        mkdir -p /dev/net 2>/dev/null || true
        [ -e /dev/net/tun ] || mknod /dev/net/tun c 10 200 2>/dev/null || true
        chmod 666 /dev/net/tun 2>/dev/null || true
        nohup '$TSD_BIN' --state='$TS_STATE' --socket='$TS_SOCK' --tun=tailscale0 > '$TS_LOG' 2>&1 &
    "
    sleep 2.5

    if ! run_su "pidof tailscaled || pgrep -x tailscaled" >/dev/null 2>&1; then
        echo "[!] Kernel khong ho tro /dev/net/tun -> chuyen sang userspace-networking..."
        run_su "nohup '$TSD_BIN' --state='$TS_STATE' --socket='$TS_SOCK' --tun=userspace-networking > '$TS_LOG' 2>&1 &"
        sleep 2.5
    fi

    echo "[*] Dang dang nhap tu dong bang Auth Key..."
    run_su "'$TS_BIN' --socket='$TS_SOCK' up --authkey='$TS_KEY' --hostname='$TS_HOST' --accept-dns=false" || {
        echo "[LOI] Dang nhap Tailscale that bai! Log:"
        run_su "tail -n 15 '$TS_LOG'" 2>/dev/null || true
        exit 1
    }

    # Fix Android policy routing de goi tin 100.64.0.0/10 luon di qua tailscale0
    run_su "
        ip rule list 2>/dev/null | grep -q 'to 100.64.0.0/10' || ip rule add to 100.64.0.0/10 lookup main pref 5000 2>/dev/null || true
        ip rule list 2>/dev/null | grep -q 'from 100.64.0.0/10' || ip rule add from 100.64.0.0/10 lookup main pref 5001 2>/dev/null || true
    "
    sleep 1
    MODE="lan"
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

# 5. Che do Auto-Smart: Neu thay Tailscale (100.x.x.x) thi dung vinh vien luon
TS_IP="$(get_tailscale_ip)"
if [ "$MODE" = "auto" ] && [ -n "$TS_IP" ]; then
    MODE="lan"
fi

if [ "$MODE" = "lan" ]; then
    LAN_IP="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')"
    echo "========================================================"
    echo "  ADB ROOT (CHE DO VINH VIEN 24/7) DA SAN SANG"
    if [ -n "$TS_IP" ]; then
        echo "  [TAILSCALE IP CO DINH] PC chay:"
        echo "      adb connect $TS_IP:$PORT"
        echo "      adb -s $TS_IP:$PORT shell \"su -c id\""
    else
        echo "  [!] CHUA THAY TAILSCALE (100.x.x.x) TREN MAY NAY!"
        echo "  IP noi bo: ${LAN_IP:-KHONG_CO}:$PORT"
        echo "  -> Hay dung --tskey tskey-auth-XXX de tu noi Tailscale,"
        echo "     hoac bo --lan de dung Tunnel xuyen NAT!"
    fi
    echo "========================================================"
    echo "[*] Watchdog dang giu adbd song 24/7 (Ctrl+C de thoat)..."
    wait "$WATCHDOG_PID"
    exit 0
fi

# 6. Che do UGPhone fallback: Mo duong ham TCP xuyen NAT qua Pinggy (port 443)
if ! command -v ssh >/dev/null 2>&1; then
    echo "[*] Dang cai openssh cho Termux (mirror Cloudflare sieu nhanh)..."
    ensure_fast_apt
    DEBIAN_FRONTEND=noninteractive apt install -y -o Dpkg::Options::="--force-confold" openssh
fi

echo "========================================================"
echo "  CHE DO XUYEN NAT TU DONG (PINGGY TCP TUNNEL)"
echo "========================================================"
echo "  1. Cho dong 'tcp://xxx.pinggy-free.link:PORT' hien ra."
echo "     (Neu hoi Password -> bam Enter de trong)"
echo "  2. Tren PC go: adb connect HOST:PORT"
echo "  3. Muon xai VINH VIEN khong doi link -> them co:"
echo "     --tskey tskey-auth-XXXX"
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
