# Instalador do Claude Code Always-On

Monta numa VPS Ubuntu o essencial do guia [Claude Code Always-On](https://joaosavi.github.io/always-on/): swap, o slice dos agentes com teto de memória, o [T3 Code](https://t3.codes) com o orquestrador numa thread, o comando `agent` e o timer que cuida dos agentes. O Cockpit e o ai-memory são passos opcionais do guia, e os scripts deles vêm junto em `bin/`.

A lista exata do que o `install.sh` escreve está no topo dele. Leia antes de rodar, e confira com `--check`, que não escreve nada.

Rode depois dos passos 1 a 5 do guia, com o usuário das sessões, sudo sem senha e o login do Claude Code feito:

```sh
curl -fsSL https://joaosavi.github.io/always-on/scripts/get.sh | sh
nano ~/always-on/config.env      # ORCHESTRATOR=<nome do orquestrador>
less ~/always-on/install.sh
~/always-on/install.sh --check   # mostra o que falta, sem escrever
~/always-on/install.sh
~/always-on/install.sh --check   # sai com 0 quando nada falta
```

O `install.sh` pode rodar de novo: grava só o arquivo que falta ou mudou. O `CLAUDE.md`, o `projects.json` e o `hosts.json` do orquestrador ele cria uma vez, e depois quem edita é você.

| Arquivo | O que faz |
|---|---|
| `install.sh` | Instala e confere tudo, com os valores do `config.env` |
| `bin/agent` | Abre, lista e encerra os agentes, cada um numa thread do T3 Code, escolhe a máquina com vaga e guarda a fila |
| `bin/claude-capped` | O Claude Code que o T3 chama em cada thread: sobe o `claude` num scope do slice, com o teto do projeto |
| `bin/orchestrator-context` | Hook da pasta do orquestrador: põe na conversa as tarefas abertas e os agentes vivos |
| `bin/memstat` | Mostra o uso e os limites de cada slice e a pressão de memória |
| `pc/` | O instalador do seu computador e o que o `CLAUDE.md` ganha lá, para o computador virar mais vagas |
| `templates/` | O `CLAUDE.md` do orquestrador, um `projects.json` e um `hosts.json` de exemplo |
| `bin/cockpit-panel`, `bin/ai-memory-sync` | Opcionais, fora do `install.sh`: o painel do Cockpit como serviço e o espelho do ai-memory |

O nome do orquestrador, o slice, o endereço do T3, o modelo e a thread do orquestrador ficam em `~/.config/always-on/env`, que o `agent`, o `claude-capped` e o `agent-tick.timer` leem.
