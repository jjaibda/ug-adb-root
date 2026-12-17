# UGPhone / Termux ADB + Root Bridge

Chạy 1 dòng trên Termux để tự kéo bản mới nhất từ GitHub, bật dbd port 5555 quyền Root, giữ sống bằng watchdog và tự mở tunnel xuyên NAT (.pinggy.io:443):

### 1. Chế độ UGPhone (xuyên NAT — mặc định)
```bash
curl -fsSL https://raw.githubusercontent.com/jjaibda/ug-adb-root/main/termux_adb_root.sh -o ~/adb_root.sh && chmod +x ~/adb_root.sh && bash ~/adb_root.sh
```

### 2. Chế độ LAN / Tailscale (không dùng Pinggy)
```bash
curl -fsSL https://raw.githubusercontent.com/jjaibda/ug-adb-root/main/termux_adb_root.sh -o ~/adb_root.sh && chmod +x ~/adb_root.sh && bash ~/adb_root.sh --lan
```

### 3. Tắt ADB TCP
```bash
bash ~/adb_root.sh --stop
```