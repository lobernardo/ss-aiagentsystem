# Clarifier — perguntas (analyze) — scansolo-correcao-loops-qualificacao

SPEC: `.spec/features/scansolo-correcao-loops-qualificacao/SPEC.md` (v1.0, tier complete). Marcadores abertos: 3.
Ordem por risco de retrabalho (contrato > regra de negócio > edge case > premissa).

## Q-01 [Marker] ref RF-11 / UI-03 / CT-01 — o que é "0 pendências do agente"?
Hoje o lead `aguardando_artur` parado há mais de 48 h entra na lista "Parados" e no contador `stalled` do funil (`ReportBuilder#stalled`, `StallReason`). O protótipo só troca rótulos.
- (A) Só rótulos: motivo "Entregue ao comercial", ação "Nenhuma: atendimento com o comercial"; o lead continua em "Parados" e em `stalled`. Sem mudança de contrato.
- (B) **Recomendado.** Excluir `aguardando_artur` da lista "Parados" e do contador `stalled` (o lead não é pendência do agente), mantendo os rótulos novos onde o status aparece (Kanban, detalhe, filtro). CT-01 passa a documentar que `stalled` não inclui esse status; snapshots antigos ficam como estão.
- (C) Como (B), mas mostrar esses leads num bloco/contador separado "Com o comercial" no relatório (novo campo em CT-01).
Também: a lista em massa "Pedidos aguardando o Artur" (`HANDLED_MANUALLY.BULK.TITLE`) muda para "Pedidos entregues ao comercial"? Sugestão: sim (só texto).
Impacto: (A) não cumpre literalmente o critério 10 se "pendência" = "Parados"; (B)/(C) mudam a consulta do relatório e testes de `report_builder`; (C) acrescenta contrato e UI.

## Q-02 [Marker] ref RNF-09 / RF-04 / critério 5 — o que conta como "texto de valores"?
- (A) **Recomendado.** Só `email_first.before_qualified` e `before_qualified_ask` (máx. 1 por conversa). `quote_pending` (enviado ao concluir) e `quote_sent` (pós-qualificação) ficam fora do limite, como no protótipo.
- (B) Incluir `quote_pending` no limite: se `before_qualified*` já saiu, a mensagem de conclusão usa uma versão sem valores/prazos (novo texto em `en.yml`).
- (C) Incluir tudo (`before_qualified*`, `quote_pending`, `quote_sent`): no máximo 1 menção de valores por conversa, em qualquer etapa.
Impacto: (A) permite 2 mensagens com valores no critério 5 (1 antes + 1 na conclusão); (B) exige texto de conclusão alternativo e regra no `AttemptRunner`; (C) altera também a escada de `qualificado`, o que conflita com o critério 7 (regressão "continua igual").

## Q-03 [Contradiction] ref RF-02 — `email_envio_proposta` `inferido` também preenche `email`?
A entrada diz "satisfeito por `email_envio_proposta` **confirmado**". A SPEC ampliou para `confirmado` **ou** `inferido` e espelha no `contact.email`, que é o destino da proposta (RF-09 b).
- (A) **Recomendado.** Só `confirmado` preenche `email` e `contact.email` (fiel à entrada). Um `inferido` não espelha; o `email` segue `faltante` e o agente pergunta.
- (B) `confirmado` ou `inferido` preenchem `email` (status copiado), mas só `confirmado` espelha no `contact.email`. Com RF-01, conclui e sai "(a confirmar)" no e-mail ao comercial.
- (C) Manter a SPEC atual: ambos preenchem e ambos espelham.
Impacto: (C) pode mandar a proposta aprovada para um endereço deduzido pelo modelo e não confirmado pelo lead; (A) pode deixar o critério 2 dependente de o modelo marcar `confirmado`.

## Q-04 [Marker] ref RNF-08 / RF-10 / critério 9 — como é o replay de dezembro?
O repo não tem fixture nem harness; o protótipo usou simulador externo.
- (A) **Recomendado.** Fixtures anonimizadas versionadas em `spec/fixtures/scan_solo/replay/dezembro/` (só texto do lead + saídas do modelo gravadas: resposta e ações), rodadas por um spec determinístico dentro de `./scripts/ralph-test.sh`. Conjunto = os 15 leads afetados pelo texto fixo + os 3 de `inferido` + 2 de e-mail + 2 de interrogatório (~20 conversas, número exato definido pelo dev).
- (B) Mesmo conjunto, mas o replay chama o LLM real, fora da suíte, como script manual com relatório; o critério 9 vira verificação de release, não teste automatizado.
- (C) Sem replay no repo: o critério 9 é coberto pelos ACs unitários/de turno (crit. 1 a 6) e o replay do simulador externo fica como evidência anexada.
Impacto: (A) dá teste estável, mas saídas gravadas não pegam regressão de prompt (RF-10 vira só "o prompt contém a regra"); (B) pega o comportamento real, mas não entra em RNF-07 e custa chamadas; (C) remove RNF-08 como requisito verificável. Em todos, RNF-04 exige anonimização (0 telefone/e-mail/nome).

## Observações sem pergunta (para o PLAN, não bloqueiam)
- RF-04 cita "prazo" mas a lista de motivos não tem motivo de prazo dedicado; conferir se `assunto_orcamento` cobre prazo.
- RF-05 conta o 1º pedido "na oportunidade" sem janela de tempo: um pedido antigo faz o próximo, semanas depois, já encaminhar. Aceitável se intencional.
- RF-09: todos os chamadores atuais de `EmailThread.post!` (request, update, reply_processor, approval_request, notifications/email_adapter) usam `Mailbox.resolve!(...).recipient`; só `delivery_service` usa o contato. A trava não quebra outro fluxo, desde que `Mailbox#recipient` seja o `quote_recipient_email` publicado.
