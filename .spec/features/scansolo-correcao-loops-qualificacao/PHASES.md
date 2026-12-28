# Phases: scansolo-correcao-loops-qualificacao

Gerado por /plan a partir de PLAN.md — view executável para `./ralph.sh .spec/features/scansolo-correcao-loops-qualificacao/PHASES.md`.

Regras para todas as fases:
- Nenhuma migração (`git diff --stat adfaba99b0 -- db/` vazio, comparando com a base).
- i18n só em `config/locales/en.yml` e `app/javascript/dashboard/i18n/locale/en/scansolo.json` (conteúdo pt-BR).
- Repo público: só `@example.com`, o número fictício `+5511999999999` e nomes genéricos. Nenhum texto de conversa real. "Luciano" nunca aparece em texto de produto; o texto externo nomeia só "Artur".
- Camadas (`docs/agents/architecture.md`, `docs/agents/domain_rules.md`): regra só em `app/services/scan_solo/`. `LeadState::Writer` é o único escritor do estado do lead. `Commercial::EscalationGate` é puro e chamado só por `Commercial::EscalationService`. A trava de destinatário fica só em `Quote::EmailThread.post!`, sem guardas repetidas nos chamadores. O Vue não classifica `commercial_status`.
- Rodar rspec/vitest no container de teste. O agente não faz commit, push nem deploy; o commit por fase é do Ralph.
- Teste existente que quebra por mudança prevista na SPEC é atualizado na mesma fase, sem remover cobertura. O `./scripts/ralph-test.sh` roda ao fim de cada fase e precisa terminar verde.

## Phase 1: Regras puras, textos e prompt

Antes de implementar, leia:
1. `.spec/features/scansolo-correcao-loops-qualificacao/SPEC.md` — requisitos RIGID que esta fase cobre
2. `.spec/features/scansolo-correcao-loops-qualificacao/PLAN.md` — decomposição completa, dependências e riscos

- [ ] T01 — Conclusão com obrigatório `inferido` (`unanswered_labels`)
      Arquivos: `app/services/scan_solo/qualification/field_resolver.rb`, `app/services/scan_solo/lead_state/completion_service.rb`, `spec/services/scan_solo/lead_state/completion_service_spec.rb`, `spec/services/scan_solo/qualification/field_resolver_spec.rb`
      Mudança: criar `FieldResolver#unanswered_labels` (obrigatórios `faltante`, rótulos fora do catálogo incluídos) e usá-lo em `proposal_gate_missing_labels` quando a qualificação estiver `concluida`. `CompletionService#all_required_answered?` = `fields.present? && unanswered_labels.empty?`. `SATISFIED_STATUSES`, `missing_labels` e `collected` não mudam.
      Cobre: RF-01, RF-03
      Acceptance criteria: com `area` `inferido` e os demais obrigatórios respondidos, `CompletionService.call` devolve `true`, a etapa vai para `qualificado` e `lead_state` fica `concluida`. Com 1 obrigatório `faltante`, devolve `false` e grava 0 `AuditEvent`. Lista de obrigatórios vazia não conclui. `SATISFIED_STATUSES == %w[confirmado nao_informado]`. `consumer_consistency_spec.rb` passa sem edição.
      Testes: `spec/services/scan_solo/lead_state/completion_service_spec.rb` — conclui com `inferido`, não conclui com `faltante`, CNPJ de PDF conclui; `spec/services/scan_solo/qualification/field_resolver_spec.rb` — `unanswered_labels` por status
- [ ] T02 — `email_envio_proposta` confirmado preenche `email` vazio
      Arquivos: `app/services/scan_solo/lead_state/writer.rb`, `app/services/scan_solo/actions/qualification_field_action.rb`, `spec/services/scan_solo/lead_state/writer_spec.rb`, `spec/services/scan_solo/actions/qualification_field_action_spec.rb`
      Mudança: `Writer#answered?(key)` (status `confirmado`/`inferido`). Na action, guardar o `email_envio_proposta` aceito (`:applied`/`:unchanged`) só com status `confirmado`. Depois de todos os pares, `fill_main_email!` chama `write_state_field('email', 'email', valor, 'confirmado')` quando `!writer.answered?('email')`. A action não lê `lead_state.fields` nem `['status']`.
      Cobre: RF-02
      Acceptance criteria: só `email_envio_proposta` confirmado → `email` com o mesmo valor `confirmado` e `contact.email` preenchido. Com `email_envio_proposta = A` e `email = B` → `email = B` e `contact.email = B`. Com `email` já B e nova chamada só com A → `email` continua B. Com A `inferido` → `email` continua `faltante` e `contact.email` inalterado. O static check de `consumer_consistency_spec.rb` fica verde.
      Testes: `spec/services/scan_solo/actions/qualification_field_action_spec.rb` — os 4 casos do RF-02; `spec/services/scan_solo/lead_state/writer_spec.rb` — `answered?` por status
- [ ] T03 — Pergunta de identidade e pedido de pessoa repetido no gate puro
      Arquivos: `app/services/scan_solo/commercial/rules.rb`, `app/services/scan_solo/commercial/escalation_gate.rb`, `spec/services/scan_solo/commercial/rules_spec.rb`, `spec/services/scan_solo/commercial/escalation_gate_spec.rb`
      Mudança: `Rules.identity_question?(text)` com texto transliterado, `IDENTITY_PATTERN` e `PERSON_REQUEST_PATTERN`, que anula o primeiro. `EscalationGate.decide(..., human_request_repeated: false)` devolve `:approved` só em `PRE_QUALIFIED_STAGES = %w[novo_lead em_contato em_qualificacao]`. O gate continua sem escrita, LLM ou HTTP.
      Cobre: RF-05, RF-06
      Acceptance criteria: `identity_question?` é `true` para "Estou conversando com inteligência artificial?", "Você é uma IA?", "vc é robô?" e "Você é uma pessoa de verdade?". É `false` para "Falar com atendente", "Quero falar com uma pessoa, não com robô", "Posso falar com um humano?", "A obra ia começar amanhã", "Preciso de um orçamento" e `nil`. `decide` com `human_request_repeated: true` aprova só nas 3 etapas pré-qualificadas, e a matriz de `qualificado/proposta_enviada/negociacao` fica idêntica à atual.
      Testes: `spec/services/scan_solo/commercial/rules_spec.rb` — casos acima; `spec/services/scan_solo/commercial/escalation_gate_spec.rb` — matriz com e sem `human_request_repeated`
- [ ] T04 — Desconto percentual barrado como preço
      Arquivos: `app/services/scan_solo/ai_turn/output_validator.rb`, `spec/services/scan_solo/ai_turn/output_validator_spec.rb`
      Mudança: estender `PRICE_PATTERN` com `\d\s?%\s(de\s)?desconto|desconto\sde\s\d`.
      Cobre: RF-04, RNF-03
      Acceptance criteria: "10% de desconto", "10 % desconto" e "desconto de 10" são bloqueados com claim `price`. "100% das áreas" e "prazo de 10 dias" não são bloqueados.
      Testes: `spec/services/scan_solo/ai_turn/output_validator_spec.rb` — positivos e negativos de desconto; rodar `spec/integration/scan_solo/escalacao_filtrada_spec.rb` e `spec/integration/scan_solo/escalacao_comercial_wame_spec.rb` (fixture "10% de desconto à vista.") e atualizar nesta fase se quebrarem por esta mudança
- [ ] T05 — Textos backend aprovados e exceção customizada
      Arquivos: `config/locales/en.yml`, `lib/custom_exceptions/scan_solo.rb`, `spec/services/scan_solo/commercial/whatsapp_link_spec.rb`
      Mudança: adicionar em `en.yml` as 8 chaves com a redação aprovada pelo Leo, copiada exatamente (lista completa em PLAN.md T05). Os textos fixos existentes não mudam.
        - `scan_solo.delivery.ai_reply_failed`: `A resposta da IA não foi entregue ao cliente: %{reason}. Ele não recebeu a última mensagem.`
        - `scan_solo.commercial.human_request.first`: `Sou o especialista virtual da ScanSOLO e posso adiantar o seu pedido por aqui, para o comercial já receber tudo pronto. Se preferir falar com uma pessoa, é só me dizer.`
        - `scan_solo.commercial.human_request.approved`: `Claro! Você pode falar direto com o Artur, do nosso comercial, pelo WhatsApp: %{link} ou pelo e-mail %{email}.`
        - `scan_solo.commercial.human_request.approved_repeat`: `Se ele demorar a responder, escreva para %{email}. Aqui está de novo o WhatsApp do Artur, do nosso comercial: %{link}` (redação aprovada na revisão 2: o link é o último trecho, sem pontuação depois; R-01 resolvido)
        - `scan_solo.commercial.email_first.quote_pending_repeat`: `Seu pedido vai para o Artur, do nosso comercial, e a resposta chega por e-mail. Se quiser, escreva para %{email}.`
        - `scan_solo.qualification.fallback_reply.concluded_repeat`: `Recebido, obrigado!`
        - `scan_solo.qualification.fallback_reply.ask_repeat`: `Para o orçamento, ainda falta: %{fields}. Pode ser aproximado; se não tiver, responda "não sei".`
        - `scan_solo.qualification.fallback_reply.generic_repeat`: `Não consegui entender bem. Pode me explicar de outro jeito o que você precisa?`
        Adicionar também `CustomExceptions::ScanSolo::RecipientNotAllowed < StandardError`.
      Cobre: RF-05, RF-07, RF-08, RF-09, RNF-04
      Acceptance criteria: as 8 chaves existem em `en.yml` com exatamente os textos acima. Os valores das chaves já existentes ficam iguais aos do HEAD. Cada `*_repeat` difere da chave original e usa as mesmas interpolações. Nenhuma chave contém "Luciano". Link clicável: em `human_request.approved` e `human_request.approved_repeat` interpolados com `WhatsappLink.build`, inclusive quando o link termina em "." (saudação sem campos conhecidos ou empresa "Construtora Exemplo Ltda."), o trecho entre `https://wa.me/` e o primeiro espaço (ou o fim do texto) é igual ao link montado, nunca há "." nem outra pontuação logo depois do link (em `approved` o caractere seguinte é um espaço; `approved_repeat` termina exatamente no link) e há exatamente 1 `https://wa.me/`. `CustomExceptions::ScanSolo::RecipientNotAllowed` carrega no boot.
      Testes: `spec/services/scan_solo/commercial/whatsapp_link_spec.rb` — link clicável em `approved` e `approved_repeat`, com e sem "." no fim do link; as demais chaves são cobertas por T07, T08, T09 e T10 (sem `translation missing`)
- [ ] T06 — Ordem de decisão e regras de pessoa/IA no prompt
      Arquivos: `app/services/scan_solo/ai_turn/prompt_builder.rb`, `spec/services/scan_solo/ai_turn/prompt_builder_spec.rb`
      Mudança: em `CONTINUITY_RULES` (sempre emitidas), a regra de ordem com os 5 passos do RF-10: responder a pergunta atual, pedido de pessoa, dúvida sem resposta, 1 obrigatório faltante (todos só no início de `em_bloco`) e concluir. A regra entra no índice 6, logo antes da regra de negociação, nunca como a última: ficam 9 regras, `[-1]` continua a de `nao_informado`, `[-2]` a de negociação e `[1]` a "Responda primeiro…". Em `ESCALATION_RULES`: não repetir a explicação de valores; o 1º pedido de pessoa antes de qualificado recebe transparência e a oferta de adiantar; a pergunta sobre IA não é `escalate_to_commercial`.
      Cobre: RF-10, RF-05, RF-06, RF-04
      Acceptance criteria: o system message contém os 5 passos na ordem do RF-10, com e sem `commercial_whatsapp_number` publicado. As 3 regras de escalação novas aparecem só com o número publicado. `CONTINUITY_RULES.size == 9`, `CONTINUITY_RULES.last` é a regra de `nao_informado`, `CONTINUITY_RULES[-2]` a de negociação e `CONTINUITY_RULES[6]` a regra de ordem. Em `prompt_builder_spec.rb`, `:214` espera 9 e a lista de `[0...-2]` (`:244`) inclui a regra de ordem como 7º item; `:213`, `:215`, `:243` e `:334` ficam sem edição. `spec/integration/scan_solo/qualificacao_nao_informado_spec.rb` e `spec/integration/scan_solo/qualification_continuity_spec.rb` passam sem edição.
      Testes: `spec/services/scan_solo/ai_turn/prompt_builder_spec.rb` — ordem dos 5 passos com e sem número; presença das regras novas; tamanho 9 e índices; `spec/integration/scan_solo/qualificacao_nao_informado_spec.rb` — roda sem edição

## Phase 2: Serviços de domínio, relatório e front

Antes de implementar, leia:
1. `.spec/features/scansolo-correcao-loops-qualificacao/SPEC.md` — requisitos RIGID que esta fase cobre
2. `.spec/features/scansolo-correcao-loops-qualificacao/PLAN.md` — decomposição completa, dependências e riscos
3. `.spec/features/scansolo-correcao-loops-qualificacao/openapi.yaml` — delta do corpo do relatório (CT-01), para T11, T12 e T13

- [ ] T07 — `EscalationService`: 1º/2º pedido de pessoa e pergunta de identidade
      Arquivos: `app/services/scan_solo/commercial/escalation_service.rb`, `spec/services/scan_solo/commercial/escalation_service_spec.rb`
      Mudança: criar `HUMAN_REQUEST = 'pedido_humano'`. Uma pergunta de identidade com `pedido_humano`, em todas as etapas (inclusive `qualificado`; OQ-01 fechada), chama o gate com `commercial_request: false`, e o `:none` devolve o resultado de recusa sem auditoria, contador ou marca. `human_request_repeated?` olha os `commercial.escalation_refused` anteriores com `reason = pedido_humano` e `refusal = etapa_nao_qualificada`, ignora os de mensagens de identidade e o resultado é passado ao gate.
      Cobre: RF-05, RF-06, CT-04
      Acceptance criteria: em `em_qualificacao`, o 1º `pedido_humano` grava 1 `commercial.escalation_refused` e 0 marca. O 2º, em outro turno, grava 1 `commercial.escalated` com `escalation_reason = pedido_humano`, etapa inalterada e aviso publicado 1 vez. Pergunta de identidade com `pedido_humano` grava 0 auditorias e não muda `email_redirect_count`, em `em_qualificacao`, em `qualificado` com pedido enviado e em `negociacao`. Um refusal legado cuja mensagem é pergunta de identidade não conta como 1º pedido.
      Testes: `spec/services/scan_solo/commercial/escalation_service_spec.rb` — 1º/2º pedido, identidade em 3 etapas, refusal legado; rodar `spec/services/scan_solo/actions/escalate_to_commercial_action_spec.rb`, `spec/models/scan_solo/pipeline_opportunity_escalation_spec.rb` e `spec/services/scan_solo/negotiation/request_service_spec.rb` e atualizar nesta fase o que quebrar pela regra nova, sem remover exemplo
- [ ] T09 — Trava de destinatário em `EmailThread.post!` e correção para o destinatário publicado
      Arquivos: `app/services/scan_solo/quote/email_thread.rb`, `app/services/scan_solo/quote/reply_processor.rb`, `spec/services/scan_solo/quote/email_thread_spec.rb`, `spec/services/scan_solo/quote/reply_processor_spec.rb`
      Mudança: `ensure_recipient_allowed!` em `post!`, depois do guard de transação. São permitidos: (a) To = `quote_recipient_email` publicado e CC vazio; (b) `scansolo_origin = proposal_email` com `ProposalVersion.find_by(id:)` com `approved_at`, To = `contact.email` da oportunidade e CC = [publicado]. Qualquer outro destino grava 1 `quote_email.recipient_refused` (`subject: conversation`, `payload: { origin: }`) e levanta `RecipientNotAllowed` antes de criar a mensagem. `ReplyProcessor#post_correction!` passa a usar `Quote::Mailbox.resolve!(account).recipient`. Nada muda nos outros chamadores.
      Cobre: RF-09, CT-03
      Acceptance criteria: destino para o lead com origem diferente de `proposal_email`, versão sem `approved_at`, `proposal_email` sem `scansolo_proposal_version_id`, outro endereço ou CC não vazio em e-mail ao comercial levantam a exceção (comparada por `error.class.name`), com 0 mensagens criadas e exatamente 1 auditoria `quote_email.recipient_refused`, cujo payload não contém "@". A proposta aprovada sai com To = `contact.email` e CC = [publicado]. A correção do bloco sai com `to_emails == [quote_recipient_email publicado]`.
      Testes: `spec/services/scan_solo/quote/email_thread_spec.rb` — 5 recusas e envio aprovado; `spec/services/scan_solo/quote/reply_processor_spec.rb` — destinatário da correção; specs dos chamadores e de integração que enviam e-mail (lista em PLAN.md T09) rodam nesta fase, e quem quebrar por postar sem `quote_recipient_email` publicado ganha a config publicada no setup, sem mudar a expectativa de produto
- [ ] T10 — Nota privada e auditoria para resposta da IA não entregue (listener → reconciler)
      Arquivos: `app/services/scan_solo/conversation_listener.rb`, `app/services/scan_solo/messaging/delivery_reconciler.rb`, `spec/services/scan_solo/conversation_listener_spec.rb`, `spec/services/scan_solo/messaging/delivery_reconciler_spec.rb`
      Mudança: incluir `ai` em `ConversationListener::TEMPLATE_ORIGINS` (`conversation_listener.rb:38`), mantendo as 7 origens atuais, para que `reconcile_delivery` (linha 57) passe a resposta da IA ao `DeliveryReconciler`; atualizar o comentário § Delivery do listener. O listener só delega. No reconciler, criar `AI_REPLY_FAILED_EVENT = 'ai_reply.delivery_failed'` e `record_ai_reply_failure` só para `origin == 'ai'` com `:failed`; sucesso e pendente não ganham efeito. A oportunidade é buscada com `find_by!` (criada pelo `OpportunityBootstrapService` antes do `AiTurnJob`; A6). Sob `opportunity.with_lock`, sendo idempotente por `payload @> {message_id}`, cria 1 nota privada via `Messages::MessageBuilder` com `scan_solo.delivery.ai_reply_failed` e o erro truncado em 200, mais 1 `AuditLogger.record!` com `{ message_id:, external_error: }`. Sem reenvio.
      Cobre: RF-08, CT-02, RNF-02
      Acceptance criteria: `TEMPLATE_ORIGINS` contém `ai` e as 7 origens anteriores. Pelo evento `message_updated` (`listener.message_updated(Events::Base.new('message_updated', ...))`, com o `DeliveryReconciler` real), uma mensagem de saída `scansolo_origin: 'ai'` `failed` processada 2 vezes resulta em exatamente 1 nota privada contendo o erro e 1 auditoria `ai_reply.delivery_failed` com `subject = PipelineOpportunity` e `payload` `{message_id, external_error}`, sem mensagem pública nova. A mesma mensagem com status `sent`, `delivered` ou `read` gera 0 notas e 0 auditorias. Erro com mais de 200 caracteres sai truncado na nota. Os exemplos CT-09 existentes das origens de template e o de `proposal_follow_up` seguem verdes sem edição.
      Testes: `spec/services/scan_solo/conversation_listener_spec.rb` — bloco RF-08 pelo `message_updated` com reconciler real (failed 2x → 1 nota + 1 auditoria; sent/delivered/read → 0 notas e 0 auditorias) e `ai` chega ao reconciler stubado no bloco CT-09; `spec/services/scan_solo/messaging/delivery_reconciler_spec.rb` — idempotência, truncamento, sucesso sem efeito
- [ ] T11 — `PeriodSummary`: respondido exclui `failed` e novo `undelivered`
      Arquivos: `app/services/scan_solo/reports/period_summary.rb`, `spec/services/scan_solo/reports/period_summary_spec.rb`
      Mudança: `AND messages.status IS DISTINCT FROM 3` no lateral de resposta de `FIRST_RESPONSE_SQL`. Novo `UNDELIVERED_SQL` (`BOOL_AND(status = 3)` nas saídas públicas posteriores à 1ª entrada) e `undelivered: { total: }` no hash.
      Cobre: RF-08, CT-01, RNF-05
      Acceptance criteria: lead cuja única resposta está `failed` fica fora de `responded.total` e dentro de `undelivered.total`. Lead com `failed` e depois 1 entregue fica em `responded.total` e fora de `undelivered.total`. O tempo até a 1ª resposta ignora `failed`. O período vazio retorna `undelivered: { total: 0 }`. O número de consultas cresce exatamente 1 e segue fixo, só `SELECT` e sem `content`.
      Testes: `spec/services/scan_solo/reports/period_summary_spec.rb` — 2 cenários, tempo de resposta, hash vazio, consultas
- [ ] T12 — `ReportBuilder`: `aguardando_artur` fora de "Parados" e do contador `stalled`
      Arquivos: `app/services/scan_solo/reports/report_builder.rb`, `spec/services/scan_solo/reports/report_builder_spec.rb`
      Mudança: carregar os parados uma vez com os mesmos `includes`, classificar por `CommercialStatus.call` e descartar `aguardando_artur`. `stalled` e `funnel[].stalled` saem da mesma lista filtrada, com `active = total - stalled`. `OpportunityQuery.stalled_scope` e `StallReason` ficam inalterados.
      Cobre: RF-11, CT-01
      Acceptance criteria: oportunidade com pedido aberto e sem proposta, parada há mais de 48 h, não aparece em `stalled` nem em `funnel[].stalled` e conta em `active`. `escalado_wa` e os outros motivos seguem listados. A soma de `funnel[].stalled` é igual ao tamanho de `stalled`. O número de consultas é o mesmo para 3 e 30 parados.
      Testes: `spec/services/scan_solo/reports/report_builder_spec.rb` — exclusão de `aguardando_artur`, referência do funil atualizada, contagem de consultas
- [ ] T13 — Rótulos "Entregue ao comercial", KPI "Leads com resposta não entregue" e lista em massa
      Arquivos: `app/javascript/dashboard/i18n/locale/en/scansolo.json`, `app/javascript/dashboard/routes/dashboard/scansolo/reports/Reports.vue`, `app/javascript/dashboard/routes/dashboard/scansolo/reports/specs/Reports.spec.js`, `app/javascript/dashboard/routes/dashboard/scansolo/pipeline/specs/KanbanBoard.spec.js`, `app/javascript/dashboard/routes/dashboard/scansolo/pipeline/specs/OpportunityDetail.spec.js`, `app/javascript/dashboard/routes/dashboard/scansolo/proposals/specs/QuoteRepliesPending.spec.js`
      Mudança: em `scansolo.json`, `COMMERCIAL_STATUS.AGUARDANDO_ARTUR` e `REPORTS.STALL_REASONS.AGUARDANDO_ARTUR` passam a "Entregue ao comercial", e `REPORTS.SUGGESTED_ACTIONS.AGUARDANDO_ARTUR` a "Nenhuma: atendimento com o comercial". Nova `REPORTS.KPIS.UNDELIVERED` = "Leads com resposta não entregue". `HANDLED_MANUALLY.BULK.TITLE` passa a "Pedidos entregues ao comercial" e `BULK.EMPTY` a "Nenhum pedido entregue ao comercial." (revisão R-02). Em `Reports.vue`, nova KPI `undelivered` com `?.total ?? t('SCANSOLO.COMMON.NOT_AVAILABLE')` para o período atual e o anterior.
      Cobre: UI-01, UI-02, UI-03, RF-11, CT-01, CT-04
      Acceptance criteria: card, filtro, detalhe e relatório renderizam "Entregue ao comercial" para `aguardando_artur`. A linha do relatório com esse motivo mostra "Nenhuma: atendimento com o comercial". A KPI `undelivered` mostra o valor atual e o anterior, e um snapshot sem `undelivered` mostra "—" sem erro no console. `rg -n "Aguardando o Artur|Cobrar resposta do Artur|Pedidos aguardando o Artur" app/javascript` retorna vazio. As chaves e os valores de API não mudam.
      Testes: `app/javascript/dashboard/routes/dashboard/scansolo/reports/specs/Reports.spec.js` — motivo, ação, KPI com e sem chave; `KanbanBoard.spec.js` e `OpportunityDetail.spec.js` — rótulo; `QuoteRepliesPending.spec.js` — novo `EMPTY`

## Phase 3: Turno (AttemptRunner) e specs de integração afetados

Antes de implementar, leia:
1. `.spec/features/scansolo-correcao-loops-qualificacao/SPEC.md` — requisitos RIGID que esta fase cobre
2. `.spec/features/scansolo-correcao-loops-qualificacao/PLAN.md` — decomposição completa, dependências e riscos

- [ ] T08 — `AttemptRunner`: texto de valores limitado, fallback só de obrigatórios, variantes e pedido de pessoa
      Arquivos: `app/services/scan_solo/ai_turn/attempt_runner.rb`, `spec/services/scan_solo/ai_turn/attempt_runner_spec.rb`
      Mudança: `EMAIL_FIRST_REASONS` e `negotiation_requested?`. `reply_before_qualified!` só aplica `before_qualified*` quando o motivo é preço, prazo ou negociação, nenhum `before_qualified` saiu na conversa (`LIKE` de prefixo) e o turno não é o de `collection_offer_instructed` com resposta do modelo. Fora disso, `drop_promised_contact!` (método novo): resposta com `PLACEHOLDER` recusado vira `human_request.first` (motivo `pedido_humano`) ou o fallback. Antes de `qualificado`, placeholder recusado sempre vira texto fixo completo, mesmo com o e-mail e um campo perguntado: o retorno antecipado de `reply_before_qualified!` (`attempt_runner.rb:224`) só vale sem `PLACEHOLDER`. Pergunta de identidade (`:none`, sem auditoria, decisão `nil`): em `apply_commercial_outcome!`, se `Rules.identity_question?(message.content)` e a resposta tem `PLACEHOLDER`, trocar por `human_request.first`, em qualquer etapa. `approved` fora de `QUALIFIED_STAGES` usa `human_request.approved`, e dentro mantém `negotiation.escalation_reply`. `email_first_keys` só usa `relevant_pending_keys` no turno que inicia `em_bloco`; senão usa `eligible_keys & status[:missing_fields]` (`first(1)` em progressiva). `unrepeated_text` compara com a última saída pública e, se igual, usa a variante `*_repeat` de T05 em `fallback_reply.{concluded,ask,generic}`, `email_first.quote_pending` e `human_request.approved` (→ `approved_repeat`, OQ-02). Textos só via `I18n.t`.
      Cobre: RF-03, RF-04, RF-05, RF-06, RF-07, RF-10, RNF-02, RNF-09
      Acceptance criteria: com `before_qualified*` já enviado, a resposta do modelo sai. Com `collection_offer_instructed`, sai a resposta do modelo. `duvida_sem_resposta`/`pedido_humano` antes de `qualificado` não geram `before_qualified*`. Placeholder recusado com `pedido_humano` vira `human_request.first`. Pergunta de identidade com `PLACEHOLDER` na resposta do modelo sai exatamente como `human_request.first`, com 0 `https://wa.me/`, 0 `{{` e 0 auditorias `commercial.*`, em `em_qualificacao` e em `qualificado` com pedido enviado; sem `PLACEHOLDER`, sai a resposta do modelo. Antes de `qualificado`, placeholder recusado numa resposta com `vendas@example.com` que pergunta `metragem` sai como texto fixo completo (`human_request.first` com `pedido_humano`; `before_qualified_ask` com `assunto_orcamento`), e o exemplo "keeps the model reply and drops the placeholder (RF-06)" (`attempt_runner_spec.rb:258-268`) está atualizado para isso. O 2º pedido de pessoa gera exatamente 1 `https://wa.me/`, o texto `human_request.approved` e etapa `em_qualificacao`. O 3º, com a última saída igual ao `approved`, gera `human_request.approved_repeat` com 1 `https://wa.me/` e a mensagem terminando no link. Pergunta de identidade em `qualificado` com pedido enviado devolve a resposta do modelo, com 0 escalações e `email_redirect_count` inalterado. "É uma IA?" 2x devolve a resposta do modelo com 0 escalações. Fallback cuja última saída foi `ask` com o mesmo campo usa `ask_repeat`. Fallback com só complementares faltantes tem `asked_fields = []` e usa `generic`. `em_bloco` fora do turno de início pergunta só obrigatórios, sem `bulk_out_of_scope`. Toda tentativa enviada cria exatamente 1 mensagem pública.
      Testes: `spec/services/scan_solo/ai_turn/attempt_runner_spec.rb` — todos os casos acima, os 2 casos de placeholder da revisão 3 (identidade em 2 etapas; recusado com e-mail e campo) e casos antigos de `etapa_nao_qualificada` atualizados
- [ ] T14 — Atualizar as specs de integração que mudam por decisão
      Arquivos: `spec/integration/scan_solo/escalacao_filtrada_spec.rb`, `spec/integration/scan_solo/escalacao_comercial_wame_spec.rb`
      Mudança: em `escalacao_comercial_wame_spec` (a), só `duvida_proposta`/`assunto_orcamento` recebem o e-mail, e `duvida_sem_resposta`/`pedido_humano` não, com 0 link, 0 marca e 0 aviso em todos. Em `escalacao_filtrada_spec`, na sequência de todos os motivos mais a negociação, o texto de e-mail sai 1 vez, sem respostas idênticas seguidas, com 0 link, 0 marca, 0 escalação, contador 0 e etapa `em_qualificacao`. Os blocos de `qualificado` (escada e-mail primeiro → link) não são alterados.
      Ordem: depois de T08 (mesma fase). T08 muda o que estes 2 arquivos verificam, e o `./scripts/ralph-test.sh` do fim da fase precisa ficar verde.
      Cobre: RF-04, RF-05, RF-11, RNF-07
      Acceptance criteria: os 2 arquivos passam isolados no container. O diff só altera os exemplos citados acima. Os exemplos da escada em `qualificado` (critério 7) seguem com as mesmas respostas, contadores e eventos. Nenhum exemplo é removido.
      Testes: `spec/integration/scan_solo/escalacao_filtrada_spec.rb`, `spec/integration/scan_solo/escalacao_comercial_wame_spec.rb` — rodar isolados

## Phase 4: Integração, replay e documentação

Antes de implementar, leia:
1. `.spec/features/scansolo-correcao-loops-qualificacao/SPEC.md` — requisitos RIGID que esta fase cobre
2. `.spec/features/scansolo-correcao-loops-qualificacao/PLAN.md` — decomposição completa, dependências e riscos
3. `.spec/features/scansolo-correcao-loops-qualificacao/openapi.yaml` — corpo do relatório (CT-01), usado nos critérios 6 e 10 de T15

- [ ] T15 — Spec de integração dos critérios 1–6, 8 e 10
      Arquivos: `spec/integration/scan_solo/correcao_loops_qualificacao_spec.rb` (novo)
      Mudança: turnos reais via `TurnOrchestrator` com `MockLlmProvider` e WebMock (harness de `escalacao_filtrada_spec.rb`), cobrindo:
        - crit. 1: `area` inferida → conclusão, 1 `QuoteRequest` e "(a confirmar)" no e-mail
        - crit. 2: e-mail só para envio
        - crit. 3: "é uma IA?" 2x
        - crit. 4: "Falar com atendente" 2x
        - crit. 5: "Quero um orçamento" na 1ª mensagem
        - crit. 6: resposta `failed` propagada pelo evento `message_updated` (listener → reconciler) no `PeriodSummary`
        - crit. 8: e-mail ao lead recusado
        - crit. 10: sem cadência em `qualificado`, resposta do comercial → `awaiting_approval` e `aguardando_artur` fora de `stalled` após 48 h
      Cobre: RF-01, RF-02, RF-03, RF-04, RF-05, RF-06, RF-07, RF-08, RF-09, RF-11, RNF-02, RNF-03, RNF-04, RNF-09
      Acceptance criteria:
        - crit. 1: conclui (`qualificado`), exatamente 1 `QuoteRequest`, e-mail com o valor de `area` e "(a confirmar)", 0 complementares em `asked_fields`.
        - crit. 2: conclui.
        - crit. 3: 2 respostas de especialista virtual, 0 `before_qualified*`, 0 links, 0 `commercial.escalated`. A mesma pergunta em `qualificado` gera 0 auditorias `commercial.*`.
        - crit. 4: a 1ª sem link e com 0 `commercial.escalated`. A 2ª com 1 `wa.me` seguido de espaço, 1 `commercial.escalated`, `escalation_reason = pedido_humano` e etapa `em_qualificacao`. A 3ª sai com `human_request.approved_repeat`, terminando no link e diferente da anterior.
        - crit. 5: no máximo 1 `before_qualified*` na conversa.
        - crit. 6: com a falha propagada por `ScanSolo::ConversationListener.instance.message_updated` (nunca pela chamada direta ao `DeliveryReconciler`), fora de `responded`, dentro de `undelivered`, com 1 nota privada e 1 `ai_reply.delivery_failed`. Outra resposta da IA `delivered` pelo mesmo evento gera 0 notas e 0 auditorias.
        - crit. 8: exceção, 0 mensagens, 1 `quote_email.recipient_refused`.
        - crit. 10: 0 `CadenceAttempt` agendadas, 1 `ProposalVersion` `awaiting_approval` após resposta válida, oportunidade ausente de `ReportBuilder#stalled`.
        - Toda entrada gera exatamente 1 resposta pública e 0 preço.
      Testes: `spec/integration/scan_solo/correcao_loops_qualificacao_spec.rb` — 1 exemplo por critério
- [ ] T16 — Replay sintético determinístico (RNF-08)
      Arquivos: `spec/fixtures/files/replay_correcao_loops/01_area_inferida.json` … `07_resposta_parcial.json` (7 novos), `spec/integration/scan_solo/replay_sintetico_loops_spec.rb` (novo)
      Mudança: 7 conversas fictícias em JSON (`name`, `pattern`, `stage`, `required_fields`, `turns[{lead, model{reply, actions, asked_fields}}]`, `expect_quote_request`), 1 por padrão: obrigatório `inferido`, e-mail só para envio, "é uma IA?" repetido, atendente repetido, preço repetido, `em_bloco` e resposta parcial. O spec roda cada turno pelo `TurnOrchestrator` com `MockLlmProvider`, sem LLM real. As fixtures ficam fora de caminhos com `scan_solo` e não são YAML (ver A1 no PLAN).
      Cobre: RNF-08, RF-10, RF-07, RF-03, RNF-03, RNF-04
      Acceptance criteria: o spec carrega as 7 fixtures e falha se faltar algum dos 7 padrões. No conjunto:
        - 0 pares de mensagens públicas de saída consecutivas idênticas;
        - 0 chaves em `asked_fields` já respondidas antes do turno;
        - 100% das conversas com `expect_quote_request` terminam com `QuoteRequest`;
        - no máximo 1 `before_qualified*` por conversa;
        - 0 preço.

      Nenhuma fixture contém e-mail fora de `@example.com`, telefone além de `+5511999999999` nem nome real. O spec roda dentro de `./scripts/ralph-test.sh`.
      Testes: `spec/integration/scan_solo/replay_sintetico_loops_spec.rb` — 1 exemplo por fixture e 1 de cobertura dos padrões
- [ ] T17 — Documentação das regras alteradas
      Arquivos: `docs/agents/domain_rules.md`
      Mudança: em § Commercial escalation gate, a linha de `human_request_repeated` e a nota de identidade. Em § Lead state and qualification, a conclusão com 0 obrigatório `faltante` e `SATISFIED_STATUSES` inalterado. Em § Audit trail, `ai_reply.delivery_failed` e `quote_email.recipient_refused`, e a origem `ai` entre as reconciliadas pelo `ConversationListener`. A trava de destinatário em `EmailThread.post!`.
      Cobre: RF-01, RF-05, RF-06, RF-08, RF-09
      Acceptance criteria: `domain_rules.md` cita `human_request_repeated`, `identity_question?`, `unanswered_labels`, `ai_reply.delivery_failed`, `quote_email.recipient_refused` e `RecipientNotAllowed`. A matriz de `qualificado/proposta_enviada/negociacao` fica igual.
      Testes: n/a (revisão do diff)

## Phase 5: Gate final

Antes de implementar, leia:
1. `.spec/features/scansolo-correcao-loops-qualificacao/SPEC.md` — requisitos RIGID que esta fase cobre
2. `.spec/features/scansolo-correcao-loops-qualificacao/PLAN.md` — decomposição completa, dependências e riscos

- [ ] T18 — Gate final: suíte completa, lint e checagens RNF
      Arquivos: nenhum novo. Ajustes pontuais só em specs que a suíte acusar, ligados a critérios desta SPEC.
      Mudança: rodar `rubocop --force-exclusion` e `pnpm eslint` nos arquivos tocados e `./scripts/ralph-test.sh` até ficar verde. Conferir `git diff --stat adfaba99b0 -- db/`, refazer a busca de dados reais nas fixtures e specs novos e repetir `rg -n "scan_solo|ScanSolo|FieldResolver|AttemptRunner|EmailThread|PeriodSummary|DeliveryReconciler|EscalationGate" enterprise`. Uma falha fora da lista do RNF-07 tem a causa investigada antes de qualquer mudança de expectativa (pela regra das fases, deveria ter sido corrigida na fase da mudança). O agente não faz commit, push nem deploy; o commit por fase é do Ralph.
      Cobre: RNF-01, RNF-04, RNF-07
      Acceptance criteria: `./scripts/ralph-test.sh` termina com "Ralph test gate passed". RuboCop e ESLint sem ofensas nos arquivos tocados. `git diff --stat adfaba99b0 -- db/` vazio. A busca no overlay `enterprise/` retorna vazio. As fixtures e os specs novos não têm e-mail fora de `@example.com` nem telefone além de `+5511999999999`.
      Testes: `./scripts/ralph-test.sh` — suíte Ruby ScanSolo + Vitest ScanSolo
