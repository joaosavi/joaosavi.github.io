#!/usr/bin/env bash
# Prepara o seu computador para receber agentes da VPS: o Claude Code, o T3 Code como serviço em
# 127.0.0.1:3773 e o harness da VPS numa configuração separada, ~/.claude-vps. A ~/.claude que você usa
# no computador fica intocada. Pode rodar de novo. macOS (Apple Silicon) e Linux, inclusive o WSL 2.
#
#   ssh <usuario>@<ip-da-vps> cat .config/always-on/pc/install.sh | bash -s -- <usuario>@<ip-da-vps>
#
# Tudo o que ele copia vem da VPS, na versão que ela roda: o install.sh de lá deixa os arquivos em
# ~/.config/always-on/pc/.
#
# O que ele escreve:
#   ~/.local/bin/claude e ~/.local/share/claude, pelo instalador oficial, só se o claude falta
#   ~/.local/bin/t3, ~/.local/bin/claude-capped e ~/.local/share/t3code (o T3 Code na versão fixa)
#   ~/.claude-vps/: CLAUDE.md (o da VPS mais pc/CLAUDE.md), settings.json e skills/, copiados da VPS
#   ~/.config/always-on/claude-token, só pelo passo do token, com modo 600
#   O serviço do T3: ~/.config/systemd/user/t3code.service (Linux) ou
#   ~/Library/LaunchAgents/com.t3code.server.plist (macOS)
# Rede: o download do T3 Code no GitHub, o instalador do Claude Code e o ssh até a VPS que você passa no
# argumento. O computador nunca abre porta para fora: o T3 escuta só em 127.0.0.1.
set -euo pipefail
# Vindo por `ssh ... | bash`, o próprio script chega pelo stdin: todo ssh aqui dentro leva -n, ou ele come o resto.

VPS=${1:-}
[ -n "$VPS" ] || { echo "uso: install.sh <usuario>@<ip-da-vps>   (ou o apelido do seu ~/.ssh/config)" >&2; exit 2; }
T3_VERSION=0.1.14-nightly.20261129.5438
PORT=3773
CFG="$HOME/.claude-vps"
CONFIG="$HOME/.config/always-on"
T3_HOME="$HOME/.local/share/t3code"
BIN="$HOME/.local/bin"
export PATH="$BIN:/opt/homebrew/bin:/usr/local/bin:$PATH"

case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) key=darwin-arm64 hash=c657d6c5c81c13ebce6a1ab0cb2fb53927f60473217326619446ce76a96288b6 ;;
    Linux-x86_64) key=linux-x64 hash=9157666af41fd0e9df7c7704d93d369a4f95216fde76578e7e017a527914e469 ;;
    Linux-aarch64) key=linux-arm64 hash=f80de8de84551ac8d9d1bd16c640af7afa9529a4eb2b8ed12e7937ea3b6ef570 ;;
    *) echo "sistema $(uname -s) $(uname -m) sem build do T3 Code; no Windows, rode dentro do WSL 2" >&2; exit 1 ;;
esac
for p in curl rsync jq git python3; do
    command -v "$p" >/dev/null || { echo "falta o $p (macOS: brew install $p; Linux: sudo apt install $p)" >&2; exit 1; }
done
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }

echo "Claude Code"
[ -x "$BIN/claude" ] || curl -fsSL https://claude.ai/install.sh | bash >/dev/null
echo "  $("$BIN/claude" --version)"

echo "T3 Code $T3_VERSION"
vdir="$T3_HOME/runtime/versions/$T3_VERSION"
if [ "$(cat "$vdir/.install-complete" 2>/dev/null)" != "$T3_VERSION" ]; then
    tmp=$(mktemp -d)
    curl -fsSL -o "$tmp/t3.tgz" "https://github.com/pingdotgg/t3code/releases/download/v$T3_VERSION/t3-$T3_VERSION-$key.tar.gz"
    [ "$(sha "$tmp/t3.tgz")" = "$hash" ] || { rm -rf "$tmp"; echo "o hash do T3 Code não confere; nada instalado" >&2; exit 1; }
    mkdir -p "$vdir"
    tar -xzf "$tmp/t3.tgz" -C "$vdir" --strip-components=1
    rm -rf "$tmp"
    echo "$T3_VERSION" >"$vdir/.install-complete"
fi
mkdir -p "$BIN"
cat >"$BIN/t3" <<EOF
#!/bin/sh
export T3CODE_HOME="\${T3CODE_HOME:-$T3_HOME}"
exec "$vdir/t3" "\$@"
EOF
chmod 755 "$BIN/t3"
rsync -a "$VPS:.local/bin/claude-capped" "$BIN/claude-capped" && chmod 755 "$BIN/claude-capped"

echo "Harness da VPS em $CFG"
mkdir -p "$CFG/skills" "$CONFIG"
rsync -aL --delete "$VPS:.claude/skills/" "$CFG/skills/" 2>/dev/null || echo "  a VPS ainda não tem skills"
rsync -aL "$VPS:.claude/settings.json" "$CFG/settings.json" 2>/dev/null || echo '{}' >"$CFG/settings.json"
{ ssh -n "$VPS" cat .claude/CLAUDE.md 2>/dev/null || true; ssh -n "$VPS" cat .config/always-on/pc/CLAUDE.md; } >"$CFG/CLAUDE.md"
[ -f "$CFG/.claude.json" ] || echo '{}' >"$CFG/.claude.json"
jq '.hasCompletedOnboarding = true' "$CFG/.claude.json" >"$CFG/.claude.json.new" && mv "$CFG/.claude.json.new" "$CFG/.claude.json"

# O T3 relê o settings.json sozinho. O homePath põe as threads na configuração ~/.claude-vps.
settings="$T3_HOME/userdata/settings.json"
mkdir -p "$(dirname "$settings")"
[ -f "$settings" ] || echo '{}' >"$settings"
jq --arg bin "$BIN/claude-capped" --arg home "$CFG" '. * {
    providerInstances: {claudeAgent: {driver: "claudeAgent", displayName: "Claude", enabled: true,
                                      config: {binaryPath: $bin, homePath: $home}}},
    linkedEnvironmentsEnabled: true,
    enableProviderUpdateChecks: false}' "$settings" >"$settings.new" && mv "$settings.new" "$settings"

echo "Serviço do T3 Code em 127.0.0.1:$PORT"
if [ "$(uname -s)" = Darwin ]; then
    plist="$HOME/Library/LaunchAgents/com.t3code.server.plist"
    mkdir -p "$(dirname "$plist")"
    cat >"$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.t3code.server</string>
  <key>ProgramArguments</key><array><string>$BIN/t3</string><string>serve</string></array>
  <key>EnvironmentVariables</key><dict>
    <key>T3CODE_HOME</key><string>$T3_HOME</string>
    <key>T3CODE_HOST</key><string>127.0.0.1</string>
    <key>T3CODE_PORT</key><string>$PORT</string>
    <key>T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD</key><string>false</string>
    <key>PATH</key><string>$BIN:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
</dict></plist>
EOF
    launchctl bootout "gui/$(id -u)/com.t3code.server" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$plist"
else
    command -v systemctl >/dev/null && systemctl --user show-environment >/dev/null 2>&1 || {
        echo "o systemd do usuário não responde. No WSL, ligue o systemd em /etc/wsl.conf ([boot] systemd=true) e reinicie o WSL" >&2
        exit 1
    }
    mkdir -p "$HOME/.config/systemd/user"
    cat >"$HOME/.config/systemd/user/t3code.service" <<EOF
[Unit]
Description=T3 Code em 127.0.0.1:$PORT, para os agentes da VPS

[Service]
Environment=T3CODE_HOME=$T3_HOME
Environment=T3CODE_HOST=127.0.0.1
Environment=T3CODE_PORT=$PORT
Environment=T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD=false
Environment=PATH=$BIN:/usr/local/bin:/usr/bin:/bin
ExecStart=$BIN/t3 serve
Restart=on-failure
RestartSec=10

[Install]
WantedBy=default.target
EOF
    systemctl --user daemon-reload
    systemctl --user enable --now t3code.service
fi
for _ in $(seq 1 30); do curl -fs -m 1 -o /dev/null "http://127.0.0.1:$PORT/" && break; sleep 1; done
curl -fs -m 2 -o /dev/null "http://127.0.0.1:$PORT/" || { echo "o T3 Code não respondeu em 127.0.0.1:$PORT" >&2; exit 1; }

echo
if [ -s "$CONFIG/claude-token" ]; then
    echo "Pronto. Token do Claude em $CONFIG/claude-token."
else
    echo "Pronto. Falta o token do Claude: rode  CLAUDE_CONFIG_DIR=$CFG claude setup-token"
    echo "e grave o token com  (umask 077; cat > $CONFIG/claude-token)  colando e apertando Ctrl+D."
fi
