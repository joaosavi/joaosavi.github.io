#!/usr/bin/env bash
# Monta o essencial do Claude Code Always-On numa VPS Ubuntu: swap, o slice dos agentes, o T3 Code com o
# orquestrador numa thread, o comando agent e o timer que cuida dos agentes. O guia:
# https://joaosavi.github.io/always-on/
#
#   ./install.sh          instala. Pode rodar de novo: o que já está certo fica como está
#   ./install.sh --check  só confere, sem escrever nada, e sai com 1 quando falta alguma coisa
#
# Rode como o usuário que roda as sessões, com sudo sem senha e o login do Claude Code feito. Os valores
# vêm do config.env ao lado deste script. Leia antes de rodar: less ~/always-on/install.sh
#
# O que ele escreve, e nada além disto. <orq> é o ORCHESTRATOR e <slice> o SLICE do config.env.
#
#   Com sudo, em /etc/systemd/system:
#     <slice>.slice                 teto de memória dos agentes somados, com peso de CPU 50
#     services.slice                o servidor do T3 Code e o tick, com peso de CPU 500 e memória protegida
#     t3code.service                o servidor do T3 Code em 127.0.0.1:<T3_PORT>, ligado no boot
#     agent-tick.service e .timer   de 2 em 2 minutos
#   Com sudo, fora do systemd:
#     /swapfile e uma linha no /etc/fstab, só se a máquina não tem swap e SWAP_GB > 0 (nunca num container)
#     /etc/needrestart/conf.d/always-on.conf, só se o needrestart existe
#     apt install de python3, git, curl, jq e util-linux, só dos que faltam
#     systemctl daemon-reload, enable e start das units acima
#   Como o seu usuário:
#     ~/.local/bin: agent, claude-capped, memstat, orchestrator-context
#     ~/.local/bin/t3 e ~/.local/share/t3code/runtime, o T3 Code na versão fixa abaixo, com o hash conferido
#     ~/.local/share/t3code/userdata/settings.json   só as chaves do Claude, do modo e das atualizações
#     ~/.local/bin/claude e ~/.local/share/claude, pelo instalador oficial, só se o claude falta
#     ~/.config/always-on/env       o nome do orquestrador, o slice, a porta, o modelo e a thread do orquestrador
#     ~/.config/always-on/pc/       o instalador do seu computador e o que o CLAUDE.md ganha lá
#     ~/<orq>/CLAUDE.md, projects.json, hosts.json e .claude/settings.json   criados uma vez, depois são seus
#     ~/.claude.json                só a chave da tela de primeira vez
#   No T3 Code: o projeto ~/<orq> e a thread do orquestrador, criada uma vez.
#
# Rede: o apt, o download do T3 Code no GitHub e o curl do instalador oficial do Claude Code
# (https://claude.ai/install.sh) quando o claude falta. O T3 escuta só em 127.0.0.1.
# Não faz: firewall, SSH, usuário, Docker, T3 Connect (o acesso pelo celular), Cockpit, ai-memory,
# Telegram, WhatsApp, cofre. Esses são passos do guia.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
USER=${USER:-$(id -un)}
[ -f "$HERE/config.env" ] && . "$HERE/config.env"
ORCHESTRATOR=${ORCHESTRATOR:-$USER}
SLICE=${SLICE:-agents}
SWAP_GB=${SWAP_GB:-8}
SYSTEM_MB=${SYSTEM_MB:-1024}
SERVICES_MB=${SERVICES_MB:-512}
T3_PORT=${T3_PORT:-3773}
MODEL=${MODEL:-claude-opus-5-5}
CHECK=0
case "${1:-}" in
    --check) CHECK=1 ;;
    "") ;;
    *) sed -n '6,7p' "$0" | sed 's/^# *//' >&2; exit 2 ;;
esac

# O T3 Code na versão testada com este guia, com o hash de cada build (SHA256SUMS da release).
T3_VERSION=0.1.14-nightly.20261129.5438
t3_hash() {
    case "$1" in
        linux-x64) echo 9157666af41fd0e9df7c7704d93d369a4f95216fde76578e7e017a527914e469 ;;
        linux-arm64) echo f80de8de84551ac8d9d1bd16c640af7afa9529a4eb2b8ed12e7937ea3b6ef570 ;;
    esac
}

BIN="$HOME/.local/bin"
CONFIG="$HOME/.config/always-on"
T3_HOME="$HOME/.local/share/t3code"
UNITS=/etc/systemd/system
MISSING=0
CHANGED=0

ok()      { printf '  ok      %s\n' "$*"; }
missing() { printf '  falta   %s\n' "$*"; MISSING=$((MISSING + 1)); }
done_()   { printf '  feito   %s\n' "$*"; CHANGED=1; }
step()    { printf '\n%s\n' "$*"; }
die()     { printf 'install.sh: %s\n' "$*" >&2; exit 1; }

# put DESTINO DONO MODO < conteúdo
# Grava o arquivo quando ele não existe ou está diferente. DONO é root ou user.
put() {
    local dest=$1 owner=$2 mode=$3 tmp
    tmp=$(mktemp)
    cat >"$tmp"
    if [ -f "$dest" ] && cmp -s "$tmp" "$dest"; then
        ok "$dest"
    elif [ "$CHECK" = 1 ]; then
        if [ -f "$dest" ]; then missing "$dest está diferente"; else missing "$dest não existe"; fi
    elif [ "$owner" = root ]; then
        sudo install -m "$mode" -o root -g root "$tmp" "$dest" && done_ "$dest"
    else
        install -D -m "$mode" "$tmp" "$dest" && done_ "$dest"
    fi
    rm -f "$tmp"
}

# put_once DESTINO < conteúdo
# Grava só quando o arquivo não existe: depois dele, quem edita é você.
put_once() {
    local dest=$1
    if [ -f "$dest" ]; then
        cat >/dev/null
        ok "$dest"
    elif [ "$CHECK" = 1 ]; then
        cat >/dev/null
        missing "$dest não existe"
    else
        mkdir -p "$(dirname "$dest")"
        cat >"$dest" && done_ "$dest"
    fi
}

# env_set CHAVE VALOR: grava ou troca uma linha do ~/.config/always-on/env.
env_set() {
    local f="$CONFIG/env"
    grep -q "^$1=" "$f" 2>/dev/null && sed -i "s|^$1=.*|$1=$2|" "$f" || echo "$1=$2" >>"$f"
}

step "Pré-requisitos"
[ "$(id -u)" != 0 ] || die "rode como o usuário das sessões, não como root"
echo "$ORCHESTRATOR" | grep -Eq '^[a-z][a-z0-9-]*$' || die "ORCHESTRATOR=$ORCHESTRATOR: use letras minúsculas, números e hífen"
sudo -n true 2>/dev/null || die "o usuário $USER precisa de sudo sem senha (veja Como fazer a config inicial da VPS)"
[ -d /run/systemd/system ] || die "esta máquina não roda o systemd"
ok "usuário $USER com sudo sem senha"
apt_missing=""
for pkg in python3 git curl jq util-linux; do
    dpkg -s "$pkg" >/dev/null 2>&1 || apt_missing="$apt_missing $pkg"
done
if [ -z "$apt_missing" ]; then
    ok "python3, git, curl, jq e util-linux"
elif [ "$CHECK" = 1 ]; then
    missing "pacotes:$apt_missing"
else
    sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $apt_missing >/dev/null
    done_ "pacotes:$apt_missing"
fi
export PATH="$BIN:$PATH"
if [ -x "$BIN/claude" ]; then
    ok "claude $("$BIN/claude" --version 2>/dev/null | cut -d' ' -f1)"
elif [ "$CHECK" = 1 ]; then
    missing "o Claude Code não está instalado"
else
    curl -fsSL https://claude.ai/install.sh | bash >/dev/null
    done_ "Claude Code instalado em $BIN/claude"
fi
logged_in=0
"$BIN/claude" auth status 2>/dev/null | grep -q '"loggedIn": *true' && logged_in=1
[ "$logged_in" = 1 ] && ok "login do Claude feito" || missing "login do Claude: rode claude auth login e este script de novo"

step "Swap"
if systemd-detect-virt --container -q 2>/dev/null; then
    ok "container: o swap vem do host ($(awk '/SwapTotal/ {print int($2/1024)}' /proc/meminfo) MB)"
elif [ "$(awk 'NR > 1' /proc/swaps | wc -l)" -gt 0 ]; then
    ok "swap ligado, $(awk '/SwapTotal/ {print int($2/1024)}' /proc/meminfo) MB"
elif [ "$SWAP_GB" = 0 ]; then
    ok "sem swap, como pede SWAP_GB=0"
elif [ "$CHECK" = 1 ]; then
    missing "a máquina não tem swap"
else
    sudo fallocate -l "${SWAP_GB}G" /swapfile
    sudo chmod 600 /swapfile
    sudo mkswap -q /swapfile
    sudo swapon /swapfile
    grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
    done_ "swap de ${SWAP_GB} GB em /swapfile"
fi

step "Slice de memória"
total_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
# Num container com limite de memória, o teto real é o do cgroup, menor que o MemTotal do host.
cg_max=$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)
[ "$cg_max" != max ] && [ $((cg_max / 1048576)) -lt "$total_mb" ] && total_mb=$((cg_max / 1048576))
swap_mb=$(awk '/SwapTotal/ {print int($2/1024)}' /proc/meminfo)
max_mb=$((total_mb - SYSTEM_MB - SERVICES_MB))
high_mb=$((max_mb - 512))
[ "$high_mb" -gt 512 ] || die "a máquina tem $total_mb MB, pouco para o slice dos agentes"
echo "  memória $total_mb MB: agentes até $max_mb MB, lentos acima de $high_mb MB; serviços com $SERVICES_MB MB protegidos"
put "$UNITS/$SLICE.slice" root 644 <<EOF
[Unit]
Description=Sessões do Claude Code, com teto de memória somado

[Slice]
CPUWeight=50
MemoryHigh=${high_mb}M
MemoryMax=${max_mb}M
MemorySwapMax=$((swap_mb / 2))M
EOF
# O servidor do T3 Code e o tick respondem na hora com os agentes no teto: o peso os põe antes na CPU, e a memória
# protegida faz o kernel tirar memória dos agentes antes de tirar deles.
put "$UNITS/services.slice" root 644 <<EOF
[Unit]
Description=Serviços que respondem na hora, com prioridade sobre os agentes

[Slice]
CPUWeight=500
MemoryLow=${SERVICES_MB}M
EOF

step "Comandos em $BIN"
for f in agent claude-capped memstat orchestrator-context; do
    put "$BIN/$f" user 755 <"$HERE/bin/$f"
done
# O que o seu computador baixa no passo "Abra agentes no seu computador".
put "$CONFIG/pc/install.sh" user 755 <"$HERE/pc/install.sh"
put "$CONFIG/pc/CLAUDE.md" user 644 <"$HERE/pc/CLAUDE.md"

step "T3 Code $T3_VERSION"
case "$(uname -m)" in aarch64|arm64) key=linux-arm64 ;; x86_64) key=linux-x64 ;; *) die "arquitetura $(uname -m) sem build do T3 Code" ;; esac
vdir="$T3_HOME/runtime/versions/$T3_VERSION"
if [ "$(cat "$vdir/.install-complete" 2>/dev/null)" = "$T3_VERSION" ]; then
    ok "$vdir"
elif [ "$CHECK" = 1 ]; then
    missing "T3 Code $T3_VERSION não está instalado"
else
    tmp=$(mktemp -d)
    curl -fsSL -o "$tmp/t3.tgz" "https://github.com/pingdotgg/t3code/releases/download/v$T3_VERSION/t3-$T3_VERSION-$key.tar.gz"
    [ "$(sha256sum "$tmp/t3.tgz" | cut -d' ' -f1)" = "$(t3_hash "$key")" ] || { rm -rf "$tmp"; die "o hash do T3 Code não confere; nada instalado"; }
    mkdir -p "$vdir"
    tar -xzf "$tmp/t3.tgz" -C "$vdir" --strip-components=1
    rm -rf "$tmp"
    echo "$T3_VERSION" >"$vdir/.install-complete"
    done_ "T3 Code em $vdir"
fi
# O t3 do PATH fala com o mesmo servidor e roda a mesma versão dele.
put "$BIN/t3" user 755 <<EOF
#!/bin/sh
export T3CODE_HOME="\${T3CODE_HOME:-$T3_HOME}"
exec "$vdir/t3" "\$@"
EOF
# O T3 relê o settings.json sozinho. Vão só as chaves do kit; o resto é do T3 e da tela de Settings.
settings="$T3_HOME/userdata/settings.json"
want=$(jq -n --arg bin "$BIN/claude-capped" --arg model "$MODEL" '{
    providerInstances: {claudeAgent: {driver: "claudeAgent", displayName: "Claude", enabled: true,
                                      config: {binaryPath: $bin}}},
    defaultModelSelection: {instanceId: "claudeAgent", model: $model},
    # O "Linked environments" de Settings > Labs: sem ele, o t3 environment link recusa o seu computador.
    linkedEnvironmentsEnabled: true,
    enableProviderUpdateChecks: false}')
# O T3 regrava o arquivo e tira o que é igual ao padrão dele, como o modo full-access.
if jq -e --argjson w "$want" 'contains($w)' "$settings" >/dev/null 2>&1; then
    ok "$settings"
elif [ "$CHECK" = 1 ]; then
    missing "$settings sem o claude-capped e o modelo"
else
    mkdir -p "$(dirname "$settings")"
    [ -f "$settings" ] || echo '{}' >"$settings"
    jq --argjson w "$want" '. * $w' "$settings" >"$settings.new" && mv "$settings.new" "$settings"
    done_ "$settings"
fi
put "$UNITS/t3code.service" root 644 <<EOF
[Unit]
Description=T3 Code: o orquestrador e os agentes, em 127.0.0.1:$T3_PORT
After=network-online.target
Wants=network-online.target

[Service]
User=$USER
Environment=HOME=$HOME
Environment=T3CODE_HOME=$T3_HOME
Environment=T3CODE_HOST=127.0.0.1
Environment=T3CODE_PORT=$T3_PORT
# Sem esta, cada partida cria um projeto da pasta de partida e uma thread vazia nele.
Environment=T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD=false
Environment=PATH=$BIN:/usr/local/bin:/usr/bin:/bin
# Só o servidor. As threads sobem pelo claude-capped, cada uma num scope do slice dos agentes.
Slice=services.slice
MemoryHigh=768M
MemoryMax=1G
ExecStart=$BIN/t3 serve
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

step "Pasta do orquestrador"
mkdir -p "$CONFIG"
[ -f "$CONFIG/env" ] || { [ "$CHECK" = 1 ] || touch "$CONFIG/env"; }
for kv in "AGENT_ORCHESTRATOR=$ORCHESTRATOR" "AGENT_SLICE=$SLICE.slice" "AGENT_T3_URL=http://127.0.0.1:$T3_PORT" \
          "AGENT_MODEL=$MODEL"; do
    if grep -qx "$kv" "$CONFIG/env" 2>/dev/null; then ok "$CONFIG/env: $kv"
    elif [ "$CHECK" = 1 ]; then missing "$CONFIG/env sem $kv"
    else env_set "${kv%%=*}" "${kv#*=}" && done_ "$CONFIG/env: $kv"
    fi
done
sed -e "s/<orquestrador>/$ORCHESTRATOR/g" -e "s/<slice>/$SLICE/g" "$HERE/templates/orchestrator.md" |
    put_once "$HOME/$ORCHESTRATOR/CLAUDE.md"
put_once "$HOME/$ORCHESTRATOR/projects.json" <"$HERE/templates/projects.json"
put_once "$HOME/$ORCHESTRATOR/hosts.json" <"$HERE/templates/hosts.json"
# Ao abrir, retomar e compactar, o hook põe na conversa as tarefas abertas e os agentes vivos.
put_once "$HOME/$ORCHESTRATOR/.claude/settings.json" <<EOF
{
  "hooks": {
    "SessionStart": [
      {
        "matcher": "startup|resume|compact",
        "hooks": [{ "type": "command", "command": "$BIN/orchestrator-context", "timeout": 30 }]
      }
    ]
  }
}
EOF
if jq -e '.hasCompletedOnboarding' "$HOME/.claude.json" >/dev/null 2>&1; then
    ok "tela de primeira vez do Claude Code"
elif [ "$CHECK" = 1 ]; then
    missing "tela de primeira vez do Claude Code"
else
    [ -f "$HOME/.claude.json" ] || echo '{}' >"$HOME/.claude.json"
    jq '.hasCompletedOnboarding = true | .theme //= "dark"' "$HOME/.claude.json" >"$HOME/.claude.json.new" &&
        mv "$HOME/.claude.json.new" "$HOME/.claude.json" && done_ "tela de primeira vez do Claude Code"
fi

step "Serviços"
put "$UNITS/agent-tick.service" root 644 <<EOF
[Unit]
Description=Leva ao orquestrador o fim de cada agente, encerra o esquecido e reabre a fila
After=t3code.service

[Service]
Type=oneshot
User=$USER
# Fora do slice dos agentes: com ele no teto, o tick ainda roda.
Slice=services.slice
MemoryMax=256M
TimeoutStartSec=10min
Environment=PATH=$BIN:/usr/local/bin:/usr/bin:/bin
ExecStart=/usr/bin/python3 $BIN/agent tick
EOF
put "$UNITS/agent-tick.timer" root 644 <<'EOF'
[Unit]
Description=agent tick de 2 em 2 minutos

[Timer]
OnBootSec=2min
OnUnitActiveSec=2min
AccuracySec=10s

[Install]
WantedBy=timers.target
EOF
if [ -d /etc/needrestart/conf.d ]; then
    # O needrestart reinicia todo serviço com biblioteca trocada e cortaria o turno das threads. Quem
    # reinicia o T3 é o agent tick, quando nenhuma thread está trabalhando.
    put /etc/needrestart/conf.d/always-on.conf root 644 <<'EOF'
$nrconf{override_rc}{qr(^t3code\.service$)} = 0;
EOF
fi
if [ "$CHECK" = 0 ] && [ "$CHANGED" = 1 ]; then
    sudo systemctl daemon-reload
fi
for u in t3code.service agent-tick.timer; do
    if systemctl is-enabled -q "$u" 2>/dev/null && systemctl is-active -q "$u"; then ok "$u ligado"
    elif [ "$CHECK" = 1 ]; then missing "$u desligado"
    else sudo systemctl enable -q --now "$u" && done_ "$u ligado"
    fi
done

step "Orquestrador no T3 Code"
up=0
for _ in $(seq 1 30); do curl -fs -m 1 -o /dev/null "http://127.0.0.1:$T3_PORT/" && { up=1; break; }; sleep 1; done
thread=$(sed -n 's/^AGENT_ORCHESTRATOR_THREAD=//p' "$CONFIG/env" 2>/dev/null | tail -1 || true)
if [ "$up" = 0 ]; then
    missing "o T3 Code não responde em 127.0.0.1:$T3_PORT (journalctl -u t3code)"
elif [ -n "$thread" ]; then
    ok "thread do orquestrador $thread"
elif [ "$CHECK" = 1 ] || [ "$logged_in" = 0 ]; then
    missing "thread do orquestrador ainda não criada"
else
    "$BIN/t3" project add "$HOME/$ORCHESTRATOR" --title "$ORCHESTRATOR" >/dev/null 2>&1 || true
    thread=$("$BIN/t3" thread start "$HOME/$ORCHESTRATOR" --title "$ORCHESTRATOR" --json \
        --provider claudeAgent --model "$MODEL" \
        "Você é o orquestrador $ORCHESTRATOR. Leia o CLAUDE.md desta pasta, rode agent list e responda em uma linha que está pronto." |
        jq -r '.threadId // .thread.threadId // .id')
    [ -n "$thread" ] && [ "$thread" != null ] || die "o t3 thread start não devolveu a thread"
    env_set AGENT_ORCHESTRATOR_THREAD "$thread"
    done_ "thread do orquestrador $thread"
fi

echo
if [ "$MISSING" -gt 0 ]; then
    echo "Faltam $MISSING itens."
    exit 1
fi
echo "Tudo certo. Ligue o celular ao T3 Code (passo T3 Connect do guia) e abra a thread $ORCHESTRATOR."
