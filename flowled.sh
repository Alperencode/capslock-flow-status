#!/bin/bash
# Usage: ./flowled.sh build | install | uninstall
set -euo pipefail
cd "$(dirname "$0")"
ID=local.flowled
APP="$HOME/Applications/FlowLED.app"
AGENT="$HOME/Library/LaunchAgents/$ID.plist"

build() {
    rm -rf build
    mkdir -p build/FlowLED.app/Contents/MacOS
    swiftc -O main.swift -o build/FlowLED.app/Contents/MacOS/FlowLED
    cat > build/FlowLED.app/Contents/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>$ID</string>
    <key>CFBundleName</key><string>FlowLED</string>
    <key>CFBundleExecutable</key><string>FlowLED</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSUIElement</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>FlowLED asks Flow whether a session is running.</string>
</dict></plist>
EOF
    codesign --force --sign - build/FlowLED.app
}

code_hash() { codesign -dvvv "$1" 2>&1 | grep '^CDHash=' || true; }

forget_permissions() {
    tccutil reset ListenEvent "$ID" >/dev/null 2>&1 || true
    tccutil reset AppleEvents "$ID" >/dev/null 2>&1 || true
}

stop() {
    launchctl bootout "gui/$UID/$ID" 2>/dev/null || true
    pkill -x FlowLED 2>/dev/null || true
    sleep 1
}

case "${1:-}" in
build) build ;;
install)
    build
    stop
    # macOS ties permissions to the exact build. Drop the old ones so that it asks again
    # instead of silently refusing the new build.
    if [ -d "$APP" ] && [ "$(code_hash "$APP")" != "$(code_hash build/FlowLED.app)" ]; then
        forget_permissions
        echo "New build: macOS will ask for the permissions again."
    fi
    mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
    rm -rf "$APP"
    cp -R build/FlowLED.app "$APP"
    cat > "$AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>Label</key><string>$ID</string>
    <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/FlowLED</string><string>--work-only</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
    <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
EOF
    launchctl bootstrap "gui/$UID" "$AGENT"
    echo "Installed. Log: ~/Library/Logs/FlowLED.log" ;;
uninstall)
    stop
    rm -rf "$APP" "$AGENT"
    forget_permissions
    echo "Removed." ;;
*) sed -n 2p "$0"; exit 1 ;;
esac
