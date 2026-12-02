

# Esta máquina é o computador da pessoa

Esta sessão roda no computador da pessoa, numa thread do T3 Code aberta pelo orquestrador da VPS com
`agent start --host`. O resto deste arquivo vem da VPS, e nele vale tudo menos o que esta seção corrige.

- O computador não tem o slice dos agentes nem teto de RAM por agente. Quantos agentes rodam aqui ao
  mesmo tempo é o `max_agents` desta máquina no `hosts.json` da VPS.
- Ferramentas, credenciais e serviços que só existem na VPS ficam lá. Peça o que faltar na resposta
  final: o `agent tick` da VPS leva ao orquestrador a frase de fim e a última resposta.
- O repo fica no mesmo caminho relativo ao home que na VPS, clonado do origin. Commit e push saem daqui.
