#!/bin/bash
# Installs or updates the 3D Scanner app on the Raspberry Pi and starts it with the Pi.
set -e
cd "$(dirname "$0")"
APP=$HOME/scanner PY=$HOME/tools/bin/python
[ -x "$PY" ] || { echo "PROBLEM: $PY is missing."; exit 1; }

echo "1/5 Copying the app to $APP"
mkdir -p "$APP/scans"
cp -r app.py scanner.py scan.py web "$APP/"
cp scan_test.py "$APP/" 2>/dev/null || cp ../scan_test.py "$APP/"
cp *.onnx "$APP/" 2>/dev/null || true
[ ! -f "$HOME/isnet-general-use.onnx" ] || mv -n "$HOME/isnet-general-use.onnx" "$APP/"
for m in isnet-general-use u2netp; do          # AI models that find the outlines
    [ -f "$APP/$m.onnx" ] && continue
    echo "    Downloading $m"
    curl -fsSL -o "$APP/$m.part" "https://github.com/danielgatis/rembg/releases/download/v0.0.0/$m.onnx"
    mv "$APP/$m.part" "$APP/$m.onnx"
done
[ -f "$APP/redraw-encoder.onnx" ] || echo "    NOTE: tracing will not snap to edges, see export_mobile_sam.py"
if [ -d "$HOME/scans" ]; then                  # older scans move in with the app
    sudo chown -R "$USER": "$HOME/scans"
    rm -rf "$HOME/scans/.working"
    for f in "$HOME"/scans/*/; do [ -d "$f" ] && mv -n "$f" "$APP/scans/"; done
    rm -f "$HOME/scans/check.jpg"
    rmdir "$HOME/scans" 2>/dev/null || true
fi

echo "2/5 Installing NiceGUI and trimesh (a few minutes the first time)"
"$PY" -m pip install -q nicegui trimesh lxml networkx

echo "3/5 Allowing the app to shut the Pi down"
echo "$USER ALL=(root) NOPASSWD: $(command -v systemctl) poweroff, $(command -v rtcwake) -m mem *" > /tmp/scanner-sudo
sudo visudo -cqf /tmp/scanner-sudo && sudo install -m 440 /tmp/scanner-sudo /etc/sudoers.d/scanner-app
rm -f /tmp/scanner-sudo
sudo usermod -aG spi,gpio,video "$USER"

echo "4/5 Starting the app with the Pi"
sudo tee /etc/systemd/system/scanner.service > /dev/null <<UNIT
[Unit]
Description=3D Scanner app
After=network.target

[Service]
User=$USER
WorkingDirectory=$APP
ExecStart=$PY $APP/app.py
Restart=always
RestartSec=3
TimeoutStopSec=10

[Install]
WantedBy=multi-user.target
UNIT
sudo systemctl daemon-reload
sudo systemctl enable -q scanner
sudo systemctl restart scanner

echo "5/5 Waiting for the app"
for i in $(seq 60); do
    if curl -s -o /dev/null http://localhost:8080; then
        rm -f "$HOME/scan.py"                  # replaced by ~/scanner/scan.py
        rm -f "$HOME"/scanner_app*.zip         # the install files are not needed anymore
        [ "$PWD" = "$HOME/scanner_app" ] && cd "$HOME" && rm -rf "$HOME/scanner_app"
        echo "DONE. Open http://$(hostname).local:8080 on your phone or PC."
        exit 0
    fi
    sleep 1
done
echo "PROBLEM: the app did not start. This is why:"
sudo journalctl -u scanner -n 30 --no-pager
exit 1
