#!/usr/bin/env bash
# Helper untuk membuka layar MT5 VPS secara aman melalui SSH Tunnel (tanpa port publik)
echo "Membuka SSH Tunnel ke MT5 VPS (45.66.153.146:20322)..."
echo "Setelah berhasil login SSH, buka browser ke:"
echo "  http://localhost:6080/vnc.html?autoconnect=true&resize=scale"
echo "Password VNC: Mt5@2026"
echo "Tekan Ctrl+C di terminal ini jika sudah selesai memantau (MT5 di VPS tetap jalan 24/7)."
echo ""
exec ssh -p 20322 -L 6080:127.0.0.1:6080 -N root@45.66.153.146
