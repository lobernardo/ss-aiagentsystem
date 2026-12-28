# Implementation Plan

## Request Summary
- Objective: corrigir os loops de qualificação, que são cinco defeitos vistos na leitura de produção de 28/12/2026: obrigatório `inferido` trava a conclusão, e-mail no campo errado, interrogatório de complementares, texto fixo de valores repetido e falha de entrega invisível. Também aplicar três ajustes de regra: trava de destinatário no `EmailThread.post!`, ordem de decisão do turno e rótulo "Entregue ao comercial", com `aguardando_artur` fora de "Parados".
- Scope:
  - in: RF-01..RF-11, UI-01..UI-03, CT-01..CT-04, RNF-01..RNF-09 da SPEC v1.2. Inclui o replay sintético (6 a 8 conversas fictícias) dentro de `./scripts/ralph-test.sh`.
  - out: templates Meta, cadências, Fatia 3 e Fatia 4b, migrações, correção automática de leads antigos, reprocessamento de snapshots, reenvio automático, replay com conversas reais (validação pré-deploy fora do repo). O agente não faz commit, push nem deploy; o commit por fase é do Ralph.
- Tier: complete
- Architecture references: `AGENTS.md`, `docs/agents/architecture.md`, `docs/agents/domain_rules.md`. Regras de camada preservadas nas tasks:
  - `architecture.md` § Layer responsibilities: toda regra fica em `app/services/scan_solo/`. Controllers, listener e jobs não ganham decisão. O Vue não classifica `commercial_status`, só troca rótulos.
  - `domain_rules.md`: `LeadState::Writer` é o único escritor do estado do lead. `Pipeline::StageTransitionService` é o único caminho de etapa. `Commercial::EscalationGate` é puro e chamado só por `Commercial::EscalationService`, que é o único escritor da marca, de `email_redirect_count` e das auditorias `commercial.*`. A auditoria passa por `ScanSolo::AuditLogger.record!`.
  - `AGENTS.md`: exceções em `lib/custom_exceptions/`. A regra de elegibilidade vai no ponto de entrada compartilhado mais cedo (`EmailThread.post!` para RF-09, `EscalationService` para RF-05/RF-06), sem guardas repetidas a jusante. i18n só em `config/locales/en.yml` e `app/javascript/dashboard/i18n/locale/en/scansolo.json`. Compact class style, RuboCop com 150 colunas e Composition API.
  - Overlay `enterprise/`: `rg -n "scan_solo|ScanSolo|FieldResolver|AttemptRunner|EmailThread|PeriodSummary|DeliveryReconciler|EscalationGate" enterprise` não retorna nada (verificado em 28/12/2026, HEAD `4c1c7b2a37`). Nenhum arquivo tocado tem contraparte no overlay.
- Referência não autoritativa: `.spec/inputs/scansolo-correcao-loops-ref.patch`. Cada ponto foi conferido contra o código. As divergências estão marcadas nas tasks como **Divergência do protótipo**.

## AS IS — Componentes impactados

```mermaid
flowchart LR
  Orch["ai_turn/turn_orchestrator.rb"] -->|"chama"| Runner["ai_turn/attempt_runner.rb"]
  Runner -->|"Registry"| QFA["actions/qualification_field_action.rb"]
  QFA -->|"apply_field!"| Writer["lead_state/writer.rb"]
  Runner -->|"após ações"| Completion["lead_state/completion_service.rb"]
  Completion -->|"missing_labels vazio"| Resolver["qualification/field_resolver.rb"]
  Runner -->|"Registry"| EscAction["actions/escalate_to_commercial_action.rb"]
  EscAction -->|"chama"| EscSvc["commercial/escalation_service.rb"]
  EscSvc -->|"decide"| Gate["commercial/escalation_gate.rb"]
  Runner -->|"fallback e email_first_keys"| Projection["lead_state/projection.rb"]
  Runner -->|"valida"| Validator["ai_turn/output_validator.rb"]
  Runner -->|"envia"| Sender["ai_turn/response_sender.rb"]
  Prompt["ai_turn/prompt_builder.rb"] -->|"ESCALATION_RULES"| Orch
  Listener["conversation_listener.rb"] -->|"message_updated, só TEMPLATE_ORIGINS, sem ai"| Reconciler["messaging/delivery_reconciler.rb"]
  Builder["reports/report_builder.rb"] -->|"summary"| Summary["reports/period_summary.rb"]
  Builder -->|"stalled_scope"| OppQuery["pipeline/opportunity_query.rb"]
  Builder -->|"status"| CStatus["reports/commercial_status.rb"]
  ReplyProc["quote/reply_processor.rb"] -->|"post! para sender.email"| Thread["quote/email_thread.rb"]
  Delivery["proposal/delivery_service.rb"] -->|"post! To contato, CC comercial"| Thread
  ReportsVue["reports/Reports.vue"] -->|"t()"| I18nFront["i18n/locale/en/scansolo.json"]
```

Legenda: estado verificado no HEAD `4c1c7b2a37`. A conclusão depende de `FieldResolver#missing_labels`, em que `inferido` não satisfaz. O fallback usa `Projection#eligible_keys`, que inclui complementares. O listener só chama o `DeliveryReconciler` para as origens de `TEMPLATE_ORIGINS` (`conversation_listener.rb:38,57`), que não incluem `ai`. O `EmailThread.post!` não tem trava, e o `PeriodSummary` não olha `messages.status`.

## TO BE — Componentes propostos

```mermaid
flowchart LR
  Orch["ai_turn/turn_orchestrator.rb"] -->|"chama"| Runner["ai_turn/attempt_runner.rb (alterado)"]
  Runner -->|"Registry"| QFA["actions/qualification_field_action.rb (alterado)"]
  QFA -->|"answered? e apply_field!"| Writer["lead_state/writer.rb (alterado)"]
  Runner -->|"após ações"| Completion["lead_state/completion_service.rb (alterado)"]
  Completion -->|"unanswered_labels vazio"| Resolver["qualification/field_resolver.rb (alterado)"]
  Runner -->|"Registry"| EscAction["actions/escalate_to_commercial_action.rb"]
  EscAction -->|"chama"| EscSvc["commercial/escalation_service.rb (alterado)"]
  EscSvc -->|"identity_question?"| Rules["commercial/rules.rb (alterado)"]
  EscSvc -->|"decide com human_request_repeated"| Gate["commercial/escalation_gate.rb (alterado)"]
  Runner -->|"só obrigatórios faltantes"| Projection["lead_state/projection.rb"]
  Runner -->|"textos e variantes"| I18nBack["config/locales/en.yml (alterado)"]
  Runner -->|"valida"| Validator["ai_turn/output_validator.rb (alterado)"]
  Runner -->|"envia"| Sender["ai_turn/response_sender.rb"]
  Prompt["ai_turn/prompt_builder.rb (alterado)"] -->|"ordem RF-10"| Orch
  Listener["conversation_listener.rb (alterado)"] -->|"message_updated, inclui ai"| Reconciler["messaging/delivery_reconciler.rb (alterado)"]
  Reconciler -->|"nota privada e ai_reply.delivery_failed"| Audit["audit_logger.rb"]
  Builder["reports/report_builder.rb (alterado)"] -->|"summary com undelivered"| Summary["reports/period_summary.rb (alterado)"]
  Builder -->|"exclui aguardando_artur"| CStatus["reports/commercial_status.rb"]
  ReplyProc["quote/reply_processor.rb (alterado)"] -->|"post! para destinatário publicado"| Thread["quote/email_thread.rb (alterado)"]
  Delivery["proposal/delivery_service.rb"] -->|"post! versão aprovada"| Thread
  Thread -->|"recusa: quote_email.recipient_refused"| Audit
  Thread -->|"raise"| Exc["custom_exceptions/scan_solo.rb (alterado)"]
  ReportsVue["reports/Reports.vue (alterado)"] -->|"KPI undelivered"| I18nFront["i18n/locale/en/scansolo.json (alterado)"]
  Replay["spec/integration/scan_solo/replay_sintetico_loops_spec.rb (novo)"] -->|"lê"| Fixtures["spec/fixtures/files/replay_correcao_loops/*.json (novo)"]
```

Legenda: tasks que produzem cada nó:
- T01: `FieldResolver` e `CompletionService`.
- T02: `Writer` e `QualificationFieldAction`.
- T03: `Rules` e `EscalationGate`.
- T04: `OutputValidator`.
- T05: `en.yml` e `custom_exceptions/scan_solo.rb`.
- T06: `PromptBuilder`.
- T07: `EscalationService`.
- T08: `AttemptRunner`.
- T09: `EmailThread` e `ReplyProcessor`.
- T10: `ConversationListener` e `DeliveryReconciler`.
- T11: `PeriodSummary`.
- T12: `ReportBuilder`.
- T13: `Reports.vue` e `scansolo.json`.
- T16: replay e fixtures.

## Tasks

### T01 — Conclusão com obrigatório `inferido` (`unanswered_labels`)
- **Files**: `app/services/scan_solo/qualification/field_resolver.rb`, `app/services/scan_solo/lead_state/completion_service.rb`, `spec/services/scan_solo/lead_state/completion_service_spec.rb`, `spec/services/scan_solo/qualification/field_resolver_spec.rb`
- **Change**: em `FieldResolver`, criar `unanswered_labels`, com os obrigatórios de status `faltante`, incluindo os rótulos fora do catálogo. `proposal_gate_missing_labels` passa a usar `lead_state.concluida? ? unanswered_labels : missing_labels`. **Não** alterar `SATISFIED_STATUSES`, `missing_labels` nem `collected`. Em `CompletionService`, renomear `all_required_confirmed?` para `all_required_answered?` com `resolver.fields.present? && resolver.unanswered_labels.empty?`. A lista vazia continua sem concluir. Atualizar o comentário de cabeçalho (RF-01).
- **Covers**: RF-01, RF-03 (conclusão no mesmo turno)
- **Tests**: `completion_service_spec.rb`:
  - "concludes with a required field only inferido" substitui "does not conclude while ... inferido".
  - "does not conclude while a required field is faltante" garante 0 `AuditEvent`.
  - O caso do CNPJ de PDF conclui com `inferido`.

  `field_resolver_spec.rb`: `unanswered_labels` exclui `inferido`/`confirmado`/`nao_informado`. `spec/services/scan_solo/qualification/consumer_consistency_spec.rb` roda **sem edição**.
- **Risk**: Medium. Muda quando a qualificação conclui e, com isso, quando o e-mail ao comercial sai. Mitigação: `SATISFIED_STATUSES` intocado e `consumer_consistency_spec` como guarda.
- **Dependencies**: none

### T02 — `email_envio_proposta` confirmado preenche `email` vazio
- **Files**: `app/services/scan_solo/lead_state/writer.rb`, `app/services/scan_solo/actions/qualification_field_action.rb`, `spec/services/scan_solo/lead_state/writer_spec.rb`, `spec/services/scan_solo/actions/qualification_field_action_spec.rb`
- **Change**:
  - `Writer#answered?(key)`: status `confirmado` ou `inferido` em `lead_state.fields`. Fica no Writer porque `consumer_consistency_spec` proíbe a action de ler `lead_state.fields`/`['status']`.
  - Em `QualificationFieldAction#write_state_field`, guardar `@delivery_email = value` só quando `canonical == 'email_envio_proposta'`, `status == 'confirmado'` e `outcome` ∈ `%i[applied unchanged]`.
  - Novo passo `fill_main_email!`, depois de todos os pares e antes de `drop_invalid_native_fields`: `return if delivery_email.nil? || writer.answered?('email')`, e então `write_state_field('email', 'email', delivery_email, 'confirmado')`. Esse caminho já espelha em `contact.email` e respeita `native_already_present` (`qualification_field_action.rb:134-135`).
  - **Divergência do protótipo**: o patch aceitava qualquer status diferente de `nao_informado`, o que incluía `inferido`. A SPEC (Q-03 A) exige só `confirmado`.
- **Covers**: RF-02
- **Tests**: `qualification_field_action_spec.rb`:
  - (a) só `email_envio_proposta` confirmado → `email` com o mesmo valor `confirmado` e `contact.email` preenchido.
  - (b) `email_envio_proposta = A` e `email = B` na mesma chamada → `email = B` e `contact.email = B`.
  - (c) `email` já B e nova chamada só com A → `email` continua B.
  - (d) A `inferido` com `email` vazio → `email` continua `faltante` e `contact.email` não muda.

  `writer_spec.rb`: `answered?` para cada status. Endereços só `@example.com`.
- **Risk**: Low. A escrita passa pelo Writer existente, e o espelhamento nativo já protege um `contact.email` presente.
- **Dependencies**: none

### T03 — Pergunta de identidade e pedido de pessoa repetido no gate puro
- **Files**: `app/services/scan_solo/commercial/rules.rb`, `app/services/scan_solo/commercial/escalation_gate.rb`, `spec/services/scan_solo/commercial/rules_spec.rb`, `spec/services/scan_solo/commercial/escalation_gate_spec.rb`
- **Change**:
  - `Rules.identity_question?(text)`: texto transliterado e em minúsculas, que casa com `IDENTITY_PATTERN` e não casa com `PERSON_REQUEST_PATTERN`. Os padrões vêm do protótipo: "ia" só como substantivo (`uma ia`, `com ia`, `ia?`), `inteligencia artificial`, `robo`, `bot`, `chatbot`, e `voce`/`vc` … `pessoa`/`humano`.
  - `EscalationGate.decide` ganha `human_request_repeated: false`, que devolve `:approved` só quando `stage` ∈ `PRE_QUALIFIED_STAGES = %w[novo_lead em_contato em_qualificacao]`.
  - O gate continua puro (sem escrita, LLM ou HTTP, `domain_rules.md` § Commercial escalation gate). A matriz de `qualificado`/`proposta_enviada`/`negociacao` fica inalterada.
- **Covers**: RF-05 (decisão), RF-06 (detecção)
- **Tests**: `rules_spec.rb`:
  - casam: "Estou conversando com inteligência artificial?", "Você é uma IA?", "vc é robô?" e "Você é uma pessoa de verdade?".
  - não casam: "Falar com atendente", "Quero falar com uma pessoa, não com robô", "Posso falar com um humano?", "A obra ia começar amanhã", "Preciso de um orçamento" e `nil`.

  `escalation_gate_spec.rb`: `human_request_repeated: true` aprova só nas 3 etapas pré-qualificadas, e a matriz atual segue igual com o default `false`.
- **Risk**: Medium. Falso positivo ou negativo do padrão de identidade. Mitigação: casos-limite explícitos no spec, inclusive "ia" verbo.
- **Dependencies**: none

### T04 — Desconto percentual barrado como preço
- **Files**: `app/services/scan_solo/ai_turn/output_validator.rb`, `spec/services/scan_solo/ai_turn/output_validator_spec.rb`
- **Change**: `PRICE_PATTERN = /r\$\s?\d|\b\d+([.,]\d{2})?\s?reais\b|\d\s?%\s(de\s)?desconto|desconto\sde\s\d/i`, com comentário (RF-04/RNF-03).
- **Covers**: RF-04 (AC do `OutputValidator`), RNF-03
- **Tests**: `output_validator_spec.rb`:
  - "10% de desconto", "10 % desconto" e "desconto de 10" → bloqueados por `price`.
  - "100% das áreas" e "prazo de 10 dias" → não bloqueados.

  Regressão na mesma fase: o fixture `negotiation` de `escalacao_filtrada_spec.rb:74` e `escalacao_comercial_wame_spec.rb:63` responde "Consigo fazer 10% de desconto à vista.", que passa a casar com `PRICE_PATTERN`. O texto é trocado antes do validador nos fluxos de negociação, então a expectativa é seguir verde [UNVERIFIED]. Rodar os 2 arquivos na Phase 1; se algum quebrar por essa mudança, atualizar ali mesmo.
- **Risk**: Low. Um falso positivo só regenera ou cai no fallback.
- **Dependencies**: none

### T05 — Textos backend aprovados e exceção customizada
- **Files**: `config/locales/en.yml`, `lib/custom_exceptions/scan_solo.rb`, `spec/services/scan_solo/commercial/whatsapp_link_spec.rb`
- **Change**: em `config/locales/en.yml`, adicionar as 8 chaves abaixo com a redação aprovada pelo Leo (`.handoff/planner-decisions.md`, OQ-03), copiada **exatamente**, entre aspas simples como as chaves vizinhas. Os textos fixos que já existem (`before_qualified`, `before_qualified_ask`, `quote_pending`, `quote_sent`, `escalation_reply`, `fallback_reply.{concluded,ask,generic}` etc.) **não mudam**.
  - `scan_solo.delivery.ai_reply_failed` (nota interna): `A resposta da IA não foi entregue ao cliente: %{reason}. Ele não recebeu a última mensagem.`
  - `scan_solo.commercial.human_request.first`: `Sou o especialista virtual da ScanSOLO e posso adiantar o seu pedido por aqui, para o comercial já receber tudo pronto. Se preferir falar com uma pessoa, é só me dizer.`
  - `scan_solo.commercial.human_request.approved`: `Claro! Você pode falar direto com o Artur, do nosso comercial, pelo WhatsApp: %{link} ou pelo e-mail %{email}.`
  - `scan_solo.commercial.human_request.approved_repeat` (OQ-02, redação aprovada na revisão 2): `Se ele demorar a responder, escreva para %{email}. Aqui está de novo o WhatsApp do Artur, do nosso comercial: %{link}` O link é o último trecho da mensagem, sem pontuação depois (R-01 resolvido).
  - `scan_solo.commercial.email_first.quote_pending_repeat`: `Seu pedido vai para o Artur, do nosso comercial, e a resposta chega por e-mail. Se quiser, escreva para %{email}.`
  - `scan_solo.qualification.fallback_reply.concluded_repeat`: `Recebido, obrigado!`
  - `scan_solo.qualification.fallback_reply.ask_repeat`: `Para o orçamento, ainda falta: %{fields}. Pode ser aproximado; se não tiver, responda "não sei".`
  - `scan_solo.qualification.fallback_reply.generic_repeat`: `Não consegui entender bem. Pode me explicar de outro jeito o que você precisa?`

  **Link clicável** (decisão do desenvolvedor): o `%{link}` é o `wa.me` de `Commercial::WhatsappLink.build`, que termina no texto pré-preenchido codificado por `ERB::Util.url_encode`. Esse texto pode terminar em "." (a saudação `whatsapp_text.greeting` termina em "comercial.", e um nome de empresa pode terminar em "Ltda."), e `url_encode` não codifica o ponto. Um "." logo depois do link seria lido como pontuação final pelo linkify do WhatsApp e do painel (`MessageFormatter.js` usa `linkify`), e o fim do link ficaria ambíguo. Por isso nenhum texto põe pontuação logo depois de `%{link}`: em `approved`, o link vem seguido de espaço (" ou"); em `approved_repeat`, o link é o fim da mensagem. O ponto final depois de `%{email}` fica, como no `negotiation.escalation_reply` já em produção.

  Em `lib/custom_exceptions/scan_solo.rb`, criar `CustomExceptions::ScanSolo::RecipientNotAllowed < StandardError`, com comentário RF-09.
- **Covers**: RF-05, RF-07, RF-08, RF-09 (CT-03), RNF-04
- **Tests**: `whatsapp_link_spec.rb`, um exemplo novo para `human_request.approved` e outro para `human_request.approved_repeat`. Cada um interpola o `WhatsappLink.build` de uma oportunidade com empresa "Construtora Exemplo Ltda." e outro sem campos conhecidos, em que o link termina em "comercial.". Para cada texto:
  - o trecho entre `https://wa.me/` e o primeiro espaço (ou o fim do texto) é igual ao link montado, byte a byte;
  - em `approved`, o caractere seguinte ao link é um espaço; em `approved_repeat`, o texto termina exatamente no link (`end_with?(link)`);
  - o texto contém exatamente 1 `https://wa.me/`.

  As outras chaves são cobertas pelos specs de T07, T08, T09 e T10 (sem `translation missing`).
- **Risk**: Low. Só texto, todo aprovado pelo desenvolvedor.
- **Dependencies**: none

#### Textos para revisão
Textos novos fora da lista aprovada ou ajustados nela. Revisar antes do deploy:
- R-01 (T05) — **resolvido** (revisão 2 do desenvolvedor, 28/12/2026): `human_request.approved_repeat` reescrito e aprovado, com o link no fim da mensagem e sem pontuação depois.
- R-02 (T13): `HANDLED_MANUALLY.BULK.EMPTY` = "Nenhum pedido entregue ao comercial.". A SPEC só exige que o texto não cite "o Artur", e o protótipo não tem esse texto. A redação é proposta do plano.
- R-03 (T06): as regras novas do prompt (ordem de decisão do RF-10 e as 3 regras de pessoa/IA/valores) vêm do protótipo (`ref.patch`), com a ordem movida para `CONTINUITY_RULES`. Não são texto enviado ao cliente, mas mudam a resposta do LLM (Risco R5).

Os demais textos de tela de T13 ("Entregue ao comercial", "Nenhuma: atendimento com o comercial", "Leads com resposta não entregue" e "Pedidos entregues ao comercial") estão definidos na SPEC (UI-01..UI-03, RF-11) e não entram nesta lista.

### T06 — Ordem de decisão e regras de pessoa/IA no prompt
- **Files**: `app/services/scan_solo/ai_turn/prompt_builder.rb`, `spec/services/scan_solo/ai_turn/prompt_builder_spec.rb`
- **Change**:
  - Em `CONTINUITY_RULES` (sempre emitidas), incluir a regra de ordem com os 5 passos na sequência do RF-10: responder a pergunta atual, atender o pedido de pessoa, tratar a dúvida sem resposta, perguntar 1 **obrigatório** faltante (todos os pendentes só no turno que inicia `em_bloco`) e, sem obrigatório faltante, encerrar a coleta.
  - **Posição da regra de ordem (revisão 3, verificada em `prompt_builder.rb:37-48`)**: hoje a lista tem 8 regras, a penúltima é a de negociação (`negotiation_requested`) e a última é a de `nao_informado`. A regra de ordem entra no índice 6, logo antes da regra de negociação, e **nunca** como a última. Ficam 9 regras: `[-1]` continua a de `nao_informado`, `[-2]` continua a de negociação e `[1]` continua a regra "Responda primeiro…". Motivo: `spec/integration/scan_solo/qualificacao_nao_informado_spec.rb:133-134` exige que a seção "Regras fixas de atendimento" termine com `CONTINUITY_RULES.last` e que ela seja a de `nao_informado`.
  - Em `ESCALATION_RULES`, incluir: "não repita a explicação de valores já dada"; "1º pedido de pessoa antes de qualificado: transparência e oferta de adiantar; se insistir, a aplicação entrega o contato"; e "pergunta se é IA/pessoa não é `escalate_to_commercial`".
  - **Divergência do protótipo**: o patch pôs a ordem em `ESCALATION_RULES`, que só é emitido quando há número comercial publicado (`prompt_builder.rb:13,163-166`). O RF-10 exige a ordem em todo turno de qualificação, por isso ela vai para `CONTINUITY_RULES`.
- **Covers**: RF-10, RF-05, RF-06, RF-04 (não repetir)
- **Tests**: `prompt_builder_spec.rb`:
  - o system message contém os 5 passos na ordem, por regex com índices crescentes, com e sem `commercial_whatsapp_number`.
  - as 3 regras novas aparecem só com o número publicado.
  - atualizar as expectativas de tamanho e índice das regras fixas, sem remover nenhuma:
    - `prompt_builder_spec.rb:214`: `CONTINUITY_RULES.size` passa de 8 para 9.
    - `prompt_builder_spec.rb:244`: a lista esperada de `CONTINUITY_RULES[0...-2]` ganha a regra de ordem como 7º item (índice 6), depois de "Liste em asked_fields…".
    - `prompt_builder_spec.rb:213` (`last` = `nao_informado`), `:215` (`[1]`) e `:243` (`[-2]` = negociação) ficam sem edição.
  - `prompt_builder_spec.rb:334` monta a lista a partir das constantes, então segue verde sem edição.
  - `spec/integration/scan_solo/qualificacao_nao_informado_spec.rb` e `spec/integration/scan_solo/qualification_continuity_spec.rb:57` rodam **sem edição** na mesma fase.
- **Risk**: Medium. Muda o comportamento do LLM real, o que o replay sintético não mede (Risks R5).
- **Dependencies**: none

### T07 — `EscalationService`: 1º/2º pedido de pessoa e pergunta de identidade
- **Files**: `app/services/scan_solo/commercial/escalation_service.rb`, `spec/services/scan_solo/commercial/escalation_service_spec.rb`
- **Change**:
  - Criar a constante `HUMAN_REQUEST = 'pedido_humano'`.
  - (a) **Pergunta de identidade**: quando `reason == HUMAN_REQUEST` e `Rules.identity_question?(turn.message.content)`, chamar o gate com `commercial_request: false`, que devolve `:none`. Com `:none`, retornar o resultado CT-01 de recusa (`refusal: 'none'`) sem auditoria, sem contador e sem marca. Isso vale em **todas as etapas**, inclusive `qualificado`, `proposta_enviada` e `negociacao` (OQ-01 fechada pelo desenvolvedor; RF-06: "nem como pedido comercial").
  - (b) `human_request_repeated?`: `reason == HUMAN_REQUEST`, a mensagem atual não é de identidade e há ao menos 1 `commercial.escalation_refused` da oportunidade com `payload @> {reason: pedido_humano, refusal: etapa_nao_qualificada}` cuja `message_id` não seja pergunta de identidade. A checagem do texto antigo cobre auditorias de identidade gravadas antes do deploy.
  - Passar `human_request_repeated:` ao gate. O resto (lock, 1 decisão por turno, `escalate!` com aviso só na 1ª escalação) fica igual.
  - **Divergência do protótipo**: o patch só ignorava a identidade na contagem, de modo que em `qualificado` a pergunta ainda gerava `primeiro_pedido_email` e incrementava o contador.
- **Covers**: RF-05, RF-06, CT-04 (valores de `ESCALATION_REASONS` inalterados)
- **Tests**: `escalation_service_spec.rb`:
  - em `em_qualificacao`, 1º `pedido_humano` → 1 `commercial.escalation_refused` e 0 marca. O 2º, em outro turno, → `commercial.escalated`, `escalation_reason = pedido_humano`, etapa inalterada e aviso publicado 1 vez.
  - pergunta de identidade com `pedido_humano` → 0 auditorias, contador inalterado, em `em_qualificacao`, em `qualificado` com pedido enviado e em `negociacao` (todas as etapas, OQ-01).
  - refusal legado de identidade não conta como 1º pedido.

  Regressão na mesma fase (regra geral): `spec/services/scan_solo/actions/escalate_to_commercial_action_spec.rb`, `spec/models/scan_solo/pipeline_opportunity_escalation_spec.rb` e `spec/services/scan_solo/negotiation/request_service_spec.rb` rodam na Phase 2. O que quebrar pela regra nova do RF-05/RF-06 é atualizado em T07, sem remover exemplo.
- **Risk**: High. Muda a regra RF-01 da escalação filtrada para `pedido_humano`, porque o lead pré-qualificado passa a receber o link. Mitigação: só a partir do 2º pedido real, com spec dedicado e regressão em T14.
- **Dependencies**: T03

### T08 — `AttemptRunner`: texto de valores limitado, fallback só de obrigatórios, variantes e pedido de pessoa
- **Files**: `app/services/scan_solo/ai_turn/attempt_runner.rb`, `spec/services/scan_solo/ai_turn/attempt_runner_spec.rb`
- **Change**: as regras ficam no service, e a decisão comercial continua lida das auditorias do turno.
  - (1) **RF-04**: criar `EMAIL_FIRST_REASONS = %w[assunto_orcamento negociacao duvida_proposta]` e `negotiation_requested?(evidence)`, extraído de `commercial_request_reason`. `reply_before_qualified!(email, evidence)` só aplica `before_qualified*` quando `email_first_due?` é verdadeiro:
    - (a) motivo de preço, prazo ou negociação;
    - (b) nenhuma mensagem de saída da conversa começa com o texto `before_qualified` (`LIKE` com `Message.sanitize_sql_like`). Esse prefixo também cobre `before_qualified_ask`;
    - (c) não é o turno com `collection_offer_instructed` e resposta do modelo (`!fallback`).

    Fora disso, `drop_promised_contact!` (método novo; não existe no HEAD): se a resposta do modelo contém o `PLACEHOLDER`, que o gate recusou, troca por `commercial.human_request.first` quando o motivo é `pedido_humano`, senão por `reply_fallback!`. Sem `PLACEHOLDER`, a resposta do modelo fica.

    **Placeholder recusado antes de `qualificado` (revisão 3)**: a troca é sempre por um texto fixo completo (`before_qualified*` quando `email_first_due?`, senão `human_request.first` ou `reply_fallback!`), mesmo que a resposta do modelo contenha o e-mail publicado e pergunte um campo. O retorno antecipado de `reply_before_qualified!` que mantém a resposta do modelo com o e-mail (`attempt_runner.rb:224`) passa a valer só quando a resposta **não** contém `PLACEHOLDER`. **Divergência do protótipo**: o patch mantinha a resposta quando ela continha o e-mail, mas sem o link ela sai incompleta ("WhatsApp:  ou"). A SPEC proíbe isso, então a troca vale sempre que houver placeholder recusado.
  - (1b) **RF-06, pergunta de identidade com `PLACEHOLDER` (revisão 3)**: a pergunta "é uma IA?" faz o `EscalationService` devolver `:none`, sem auditoria (T07 a). Então `turn_commercial_decision` é `nil`, `apply_commercial_outcome!` não entra em nenhum ramo e `drop_promised_contact!` não roda. Hoje `resolve_commercial_link!` só apagaria o `PLACEHOLDER` (`attempt_runner.rb:251`), e a resposta sairia incompleta. Em `apply_commercial_outcome!`, com decisão `nil`, `ScanSolo::Commercial::Rules.identity_question?(message.content)` e `PLACEHOLDER` na resposta, trocar por `commercial.human_request.first` via `replace_reply!`. Vale em **qualquer etapa**, inclusive `qualificado`, `proposta_enviada` e `negociacao`. Sem `PLACEHOLDER`, a resposta do modelo fica (RF-06). O caso "placeholder sem pedido comercial" de uma mensagem que não é de identidade não muda (`attempt_runner_spec.rb:271-286`).
  - (2) **RF-05 aprovado**: em `apply_commercial_outcome!`, `approved` fora de `QUALIFIED_STAGES` usa `commercial.human_request.approved`, e dentro mantém `negotiation.escalation_reply`, para deixar a escada de `qualificado` inalterada (RF-11).
  - (3) **RF-03/RF-10**: `email_first_keys` devolve `relevant_pending_keys` só quando `collection[:mode] == 'em_bloco'` e `collection[:mode_source_message_id] == message.id`. Senão, `eligible_keys & status[:missing_fields]`: todos em `em_bloco` e `first(1)` em progressiva. O fallback nunca pergunta complementar fora do turno que inicia o bloco.
  - (4) **RF-07**: `unrepeated_text(key, repeat_key, **)` compara com o `content` da última mensagem de saída `private: false` da conversa. Se for igual, usa a variante `*_repeat` de T05. Aplicar em `fallback_reply.{concluded,ask,generic}`, em `email_first.quote_pending` (`etapa_nao_qualificada` concluída e `orcamento_nao_enviado`) e em `human_request.approved` → `human_request.approved_repeat` (OQ-02 fechada: variante criada). Os textos vêm só de `I18n.t`, nunca literais no service.
  - Atualizar o comentário de cabeçalho com a nova ordem.
- **Covers**: RF-03, RF-04, RF-05, RF-06 (resposta do modelo mantida), RF-07, RF-10, RNF-02, RNF-09
- **Tests**: `attempt_runner_spec.rb`:
  - `before_qualified*` já enviado → resposta do modelo mantida.
  - `collection_offer_instructed` → resposta do modelo.
  - `duvida_sem_resposta`/`pedido_humano` antes de `qualificado` → sem `before_qualified*`.
  - placeholder recusado com `pedido_humano` → `human_request.first`.
  - **revisão 3, caso 1**: pergunta de identidade com `PLACEHOLDER` na resposta do modelo → exatamente `human_request.first`, 0 `https://wa.me/`, 0 `{{` e 0 auditorias `commercial.*`. Um exemplo em `em_qualificacao` e outro em `qualificado` com pedido enviado. A mesma pergunta sem `PLACEHOLDER` → resposta do modelo.
  - **revisão 3, caso 2**: antes de `qualificado`, placeholder recusado numa resposta que contém `vendas@example.com` e pergunta `metragem` → texto fixo completo: `human_request.first` com `pedido_humano` e `before_qualified_ask` com `assunto_orcamento` (1º texto de valores). Atualiza o exemplo existente "keeps the model reply and drops the placeholder (RF-06)" (`attempt_runner_spec.rb:258-268`), que esperava a resposta do modelo sem o placeholder. O caso continua coberto, agora com a expectativa nova.
  - 2º pedido de pessoa → 1 `https://wa.me/`, começa com o texto `human_request.approved` e a etapa fica `em_qualificacao`.
  - 3º pedido de pessoa, com a última saída igual ao `approved` → `human_request.approved_repeat`, com 1 `https://wa.me/` e a mensagem terminando no link.
  - pergunta de identidade em `qualificado` com pedido enviado → resposta do modelo, 0 escalações e `email_redirect_count` inalterado (OQ-01).
  - "é uma IA?" 2x → resposta do modelo e 0 escalações.
  - fallback com última mensagem igual a `ask` com o mesmo campo → `ask_repeat`.
  - fallback com só complementares faltantes → `asked_fields = []` e `generic`.
  - `em_bloco` fora do turno de início → só obrigatórios, sem `bulk_out_of_scope`.
  - atualizar os casos de `etapa_nao_qualificada` que esperavam o texto fixo para qualquer motivo.
- **Risk**: High. É o coração do turno e cada mudança altera a resposta enviada. Mitigação: Phase 3 só com T08 e as specs de integração que ela muda (T14), spec unitário amplo, T15 e T16 de integração e replay.
- **Dependencies**: T05, T07 (constante `EscalationService::HUMAN_REQUEST` e semântica de `:none`), T01 (conclusão, para os casos de `quote_pending`)

### T09 — Trava de destinatário em `EmailThread.post!` e correção para o destinatário publicado
- **Files**: `app/services/scan_solo/quote/email_thread.rb`, `app/services/scan_solo/quote/reply_processor.rb`, `spec/services/scan_solo/quote/email_thread_spec.rb`, `spec/services/scan_solo/quote/reply_processor_spec.rb`
- **Change**:
  - Em `EmailThread.post!`, depois do guard `DeliveryInsideTransaction`, chamar `ensure_recipient_allowed!(conversation, recipient, cc, additional_attributes)` (privado de classe). O valor `published` vem de `AiAgentConfig.published_for(conversation.account)&.quote_recipient_email`, a mesma fonte de `Quote::Mailbox#recipient` (verificado em `mailbox.rb:16`). Destinos permitidos:
    - (a) `published.present? && recipient == published && cc.empty?`;
    - (b) `scansolo_origin == Proposal::DeliveryService::ORIGIN`, `ProposalVersion.find_by(id: scansolo_proposal_version_id)` com `approved_at` preenchido, `recipient == version.proposal.opportunity.contact.email` e `cc == [published]`.

    **Divergência do protótipo**: o patch usava `find`, e um id ausente ou inválido levantaria `RecordNotFound` sem auditoria. Com `find_by`, esse caso vira recusa. Qualquer outro destino grava `ScanSolo::AuditLogger.record!(subject: conversation, event_type: 'quote_email.recipient_refused', payload: { origin: additional_attributes['scansolo_origin'] })`, sem endereço, e levanta `CustomExceptions::ScanSolo::RecipientNotAllowed` antes de criar a mensagem.
  - Em `ReplyProcessor#post_correction!`, o destinatário passa a ser `ScanSolo::Quote::Mailbox.resolve!(quote_request.account).recipient`, e o argumento `message` sai.
  - O ponto de entrada compartilhado é único (`AGENTS.md` § General Guidelines). Não adicionar guardas nos 6 chamadores (`request_service`, `update_service`, `approval_request_service`, `notifications/email_adapter`, `delivery_service` e `reply_processor`).
- **Covers**: RF-09, CT-03
- **Tests**: `email_thread_spec.rb`:
  - `before` publica config com `quote_recipient_email`.
  - recusas de "outro endereço", "CC em e-mail ao comercial", "lead com origem ≠ `proposal_email`", "versão sem `approved_at`" e "`proposal_email` sem `scansolo_proposal_version_id`" → exceção (comparar `error.class.name`), 0 mensagens, 1 auditoria e payload sem `@`.
  - proposta aprovada → To = `contact.email` e CC = [publicado], com `mail.cc` correto.

  `reply_processor_spec.rb`: a correção sai com `to_emails == [quote_recipient_email publicado]`, mesmo com remetente diferente.

  Regressão na mesma fase (regra geral): rodar os specs dos 6 chamadores e os de integração que enviam e-mail (`spec/services/scan_solo/quote/`, `spec/services/scan_solo/proposal/approval_request_service_spec.rb`, `spec/services/scan_solo/proposal/delivery_service_spec.rb`, `spec/services/scan_solo/notifications/email_adapter_spec.rb`, `spec/jobs/scan_solo/quote_request_job_spec.rb`, `spec/jobs/scan_solo/quote_request_update_job_spec.rb`, `spec/jobs/scan_solo/proposal_approval_request_job_spec.rb`, `spec/integration/scan_solo/proposta_aprovacao_email_spec.rb`, `spec/integration/scan_solo/operacao_centralizada_spec.rb`). Um spec que quebra porque posta sem `quote_recipient_email` publicado ganha a config publicada no setup, na Phase 2, sem mudar a expectativa de produto. [UNVERIFIED: quais desses quebram; não foram executados no planejamento.]
- **Risk**: High. Falha fechada pode bloquear e-mails legítimos se algum chamador divergir do publicado. Mitigação: os 6 chamadores foram verificados e leem a mesma fonte, e a suíte completa roda em T18.
- **Dependencies**: T05

### T10 — Nota privada e auditoria para resposta da IA não entregue (listener → reconciler)
- **Files**: `app/services/scan_solo/conversation_listener.rb`, `app/services/scan_solo/messaging/delivery_reconciler.rb`, `spec/services/scan_solo/conversation_listener_spec.rb`, `spec/services/scan_solo/messaging/delivery_reconciler_spec.rb`
- **Change**:
  - **Listener (defeito da fiação, revisão 2)**: `ConversationListener::TEMPLATE_ORIGINS` (`conversation_listener.rb:38`) não inclui `ai`, e a guarda de `reconcile_delivery` (`conversation_listener.rb:57`) descarta a resposta da IA antes do `DeliveryReconciler`. Sem isso, a nota privada nunca sai em produção. Incluir `ai` na lista, mantendo as 7 origens atuais, e atualizar o comentário de cabeçalho (§ Delivery) para citar a resposta da IA (RF-08). O listener continua só delegando, sem decisão (`architecture.md` § Layer responsibilities). Como `reconcile_delivery` atende `message_created` e `message_updated`, a resposta da IA passa pelo reconciler nos dois eventos. No sucesso ou no pendente, ele não escreve nada: as consultas de `CadenceAttempt`/`ProposalVersion` por `message_id` não acham linha (Risco R8). **Divergência do protótipo**: o patch tem o mesmo defeito, porque só alterava o reconciler.
  - **Reconciler**: criar `AI_REPLY_FAILED_EVENT = 'ai_reply.delivery_failed'` e, em `call`, `record_ai_reply_failure if origin == 'ai'` no ramo `:failed`. Os ramos `:accepted` e pendente não ganham efeito para `ai`.
  - O método usa `ScanSolo::PipelineOpportunity.find_by!(conversation_id:)`, igual a `record_manual_lead_failure`. No fluxo normal, a oportunidade é criada pelo `OpportunityBootstrapService` antes do `AiTurnJob` (`conversation_listener.rb:70,83`; A6 confirmada), então uma resposta `ai` sem oportunidade não é alcançável, e um caso assim deve falhar alto (CLAUDE.md, sem guarda especulativa). Em `opportunity.with_lock`: se não existir a auditoria com `payload @> {message_id}`, cria 1 nota com `Messages::MessageBuilder.new(nil, message.conversation, { content: I18n.t('scan_solo.delivery.ai_reply_failed', reason: external_error.truncate(200)), private: true }).perform` e 1 `AuditLogger.record!` com `payload: { message_id:, external_error: }`.
  - Nada é reenviado. É o mesmo padrão de `record_manual_lead_failure`. A nota privada não tem `scansolo_origin`, então não volta ao reconciler.
- **Covers**: RF-08, CT-02, RNF-02
- **Tests**:
  - `conversation_listener_spec.rb`, novo bloco RF-08 pelo evento `message_updated`, com o `DeliveryReconciler` **real** (sem o stub do bloco CT-09), uma oportunidade da conversa e uma mensagem de saída `scansolo_origin: 'ai'`:
    - status `failed` com `external_error` e `listener.message_updated(Events::Base.new('message_updated', Time.zone.now, { message: }))` 2x → 1 nota privada com o erro, 1 auditoria `ai_reply.delivery_failed` e 0 mensagens públicas novas.
    - status `sent`, `delivered` e `read` (um exemplo por status, com `source_id`) → 0 notas e 0 auditorias.
  - `conversation_listener_spec.rb`, bloco CT-09 existente: os exemplos das origens de template seguem verdes sem edição, e um exemplo novo confirma que `ai` chega ao `DeliveryReconciler` stubado. "does not reconcile a message ScanSolo did not originate as a template" (`proposal_follow_up`) segue verde.
  - `delivery_reconciler_spec.rb`:
    - mensagem `origin: 'ai'` `failed` processada 2x → 1 nota privada com o erro e 1 auditoria.
    - erro com mais de 200 caracteres → nota truncada.
    - mensagem `ai` aceita (`source_id` presente, status `sent`/`delivered`/`read`) → 0 notas e 0 auditorias.
    - nenhuma mensagem pública nova.
- **Risk**: Low. A lista do listener só ganha um item. O sucesso não escreve nada, e as origens existentes não mudam.
- **Dependencies**: T05

### T11 — `PeriodSummary`: respondido exclui `failed` e novo `undelivered`
- **Files**: `app/services/scan_solo/reports/period_summary.rb`, `spec/services/scan_solo/reports/period_summary_spec.rb`
- **Change**:
  - Em `FIRST_RESPONSE_SQL`, adicionar `AND messages.status IS DISTINCT FROM 3` no lateral de resposta. Isso afeta `responded.total` e o tempo até a 1ª resposta.
  - Criar `UNDELIVERED_SQL`: oportunidades da coorte com mensagens de saída públicas posteriores à 1ª entrada, `HAVING BOOL_AND(messages.status IS NOT DISTINCT FROM 3)`.
  - Adicionar `undelivered: { total: select_value(UNDELIVERED_SQL) }`, que é 1 consulta a mais por período (RNF-05) e não lê `content` (RNF-01 de relatórios).
- **Covers**: RF-08, CT-01, RNF-05
- **Tests**: `period_summary_spec.rb`:
  - lead com única resposta `failed` → fora de `responded` e dentro de `undelivered`.
  - `failed` e depois entregue → em `responded` e fora de `undelivered`.
  - o tempo até a 1ª resposta ignora `failed`.
  - o hash vazio inclui `undelivered: { total: 0 }`.
  - o teste "only SELECTs / no content" segue verde, e o número de consultas é fixo, com +1.
- **Risk**: Medium. Muda a semântica de um KPI já publicado. Snapshots antigos ficam como estão (CT-01).
- **Dependencies**: none

### T12 — `ReportBuilder`: `aguardando_artur` fora de "Parados" e do contador `stalled`
- **Files**: `app/services/scan_solo/reports/report_builder.rb`, `spec/services/scan_solo/reports/report_builder_spec.rb`
- **Change**:
  - Carregar os parados uma vez (`stalled_records`, memoizado, com os mesmos `includes`), classificar cada um por `ScanSolo::Reports::CommercialStatus.call`, que é a única regra de status comercial e evita duplicá-la em SQL, e descartar os de `aguardando_artur`.
  - `stalled` serializa a lista filtrada. `funnel` passa a contar `stalled` por etapa a partir da mesma lista (`group_by(&:stage)`), e `active = total - stalled`.
  - `Pipeline::OpportunityQuery.stalled_scope` fica **inalterado**: o Kanban e o filtro `stale` não mudam (Assumption A4). `StallReason` também fica inalterado, porque snapshots antigos seguem com o motivo.
- **Covers**: RF-11 (AC "0 pendências do agente"), CT-01
- **Tests**: `report_builder_spec.rb`:
  - oportunidade com pedido aberto, parada há mais de 48 h → fora de `stalled` e fora de `funnel[].stalled`, contada em `active`.
  - `escalado_wa` e os outros motivos seguem na lista.
  - "matches the RF-10 reference SQL" é atualizado para a nova referência.
  - "same number of queries for 3 and 30" segue verde.
- **Risk**: Medium. O funil deixa de ser 1 `GROUP BY` SQL. Mitigação: o teste de contagem de consultas e o de "soma do funil = lista" continuam.
- **Dependencies**: none

### T13 — Rótulos "Entregue ao comercial", KPI "Leads com resposta não entregue" e lista em massa
- **Files**: `app/javascript/dashboard/i18n/locale/en/scansolo.json`, `app/javascript/dashboard/routes/dashboard/scansolo/reports/Reports.vue`, `app/javascript/dashboard/routes/dashboard/scansolo/reports/specs/Reports.spec.js`, `app/javascript/dashboard/routes/dashboard/scansolo/pipeline/specs/KanbanBoard.spec.js`, `app/javascript/dashboard/routes/dashboard/scansolo/pipeline/specs/OpportunityDetail.spec.js`, `app/javascript/dashboard/routes/dashboard/scansolo/proposals/specs/QuoteRepliesPending.spec.js`
- **Change**: em `scansolo.json`:
  - `COMMERCIAL_STATUS.AGUARDANDO_ARTUR` e `REPORTS.STALL_REASONS.AGUARDANDO_ARTUR` → "Entregue ao comercial".
  - `REPORTS.SUGGESTED_ACTIONS.AGUARDANDO_ARTUR` → "Nenhuma: atendimento com o comercial".
  - nova `REPORTS.KPIS.UNDELIVERED` = "Leads com resposta não entregue".
  - `HANDLED_MANUALLY.BULK.TITLE` → "Pedidos entregues ao comercial".
  - `HANDLED_MANUALLY.BULK.EMPTY` → "Nenhum pedido entregue ao comercial." (sem "o Artur"; redação do plano, listada para revisão em T05 R-02).

  Em `Reports.vue`, novo item de `kpis` com `kpi: 'undelivered'`, `value: current.undelivered?.total ?? t('SCANSOLO.COMMON.NOT_AVAILABLE')` e o mesmo para `previous`. A store já camelcaseia o payload (`Reports.vue:74`). As chaves e os valores de API não mudam, e o Vue não classifica nada. Tailwind e Composition API seguem como estão.
- **Covers**: UI-01, UI-02, UI-03, RF-11 (rótulo e lista em massa), CT-01 (consumo), CT-04
- **Tests**:
  - `KanbanBoard.spec.js` (card e filtro) e `OpportunityDetail.spec.js` → "Entregue ao comercial".
  - `Reports.spec.js`: linha `aguardando_artur` → novo motivo e nova ação. A KPI `undelivered` mostra o valor atual e o anterior, e um snapshot sem `undelivered` mostra "—" sem erro no console.
  - `QuoteRepliesPending.spec.js:406` → novo `EMPTY`.
  - `rg -n "Aguardando o Artur|Cobrar resposta do Artur|Pedidos aguardando o Artur" app/javascript` sem resultados.
- **Risk**: Low
- **Dependencies**: none

### T14 — Atualizar as specs de integração que mudam por decisão
- **Files**: `spec/integration/scan_solo/escalacao_filtrada_spec.rb`, `spec/integration/scan_solo/escalacao_comercial_wame_spec.rb`
- **Change**:
  - `escalacao_comercial_wame_spec` (a): `duvida_proposta`/`assunto_orcamento` recebem o e-mail, e `duvida_sem_resposta`/`pedido_humano` não. Continua com 0 link, 0 marca e 0 aviso.
  - `escalacao_filtrada_spec` ("cada motivo e uma negociação"): o texto de e-mail sai exatamente 1 vez, sem respostas idênticas seguidas, com 0 link, 0 marca, 0 escalação, contador 0 e etapa `em_qualificacao`. A sequência tem 1 só `pedido_humano` (`ESCALATION_REASONS`, `pipeline_opportunity.rb:37`), então ele continua recusado (1º pedido, RF-05).
  - Manter sem alteração os blocos de `qualificado` (escada e-mail primeiro → link, critério 7). Não remover cobertura (RNF-07).
- **Covers**: RF-04, RF-05, RF-11 (critério 7), RNF-07
- **Tests**: os próprios arquivos, rodados isolados no container.
- **Fase (revisão 3)**: Phase 3, logo depois de T08. O `./scripts/ralph-test.sh` roda ao fim de cada fase, e T08 muda o comportamento que esses 2 arquivos verificam (o exemplo `pedido_humano` de `escalacao_comercial_wame_spec` (a), linhas 93-106, deixa de receber o e-mail). Com T14 na Phase 4, o gate da Phase 3 ficaria vermelho.
- **Risk**: Medium. A expectativa de produto muda, por isso o diff deve mostrar só os ACs que mudam por decisão.
- **Dependencies**: T08 (mesma fase, executada depois)

### T15 — Spec de integração dos critérios 1–6, 8 e 10
- **Files**: `spec/integration/scan_solo/correcao_loops_qualificacao_spec.rb` (novo)
- **Change**: turnos reais via `ScanSolo::AiTurn::TurnOrchestrator` com `ScanSolo::TestMode::MockLlmProvider` (mesmo harness de `escalacao_filtrada_spec.rb:46-66`), WebMock ativo, número fictício `+5511999999999` e e-mails `@example.com`.
  - crit. 1: 10 obrigatórios publicados, 9 confirmados e `area` `inferido` → conclui, etapa `qualificado`, 1 `QuoteRequest` (via `perform_enqueued_jobs(only: ScanSolo::QuoteRequestJob)` com caixa de e-mail publicada), "(a confirmar)" no e-mail e 0 `asked_fields` complementares.
  - crit. 2: e-mail só para envio confirmado → conclui.
  - crit. 3: "Estou conversando com inteligência artificial?" 2x com `pedido_humano` → 2 respostas de especialista virtual, 0 `before_qualified*`, 0 link e 0 `commercial.escalated`. Repetir 1 vez em `qualificado`: 0 auditorias `commercial.*` (OQ-01).
  - crit. 4: "Falar com atendente" 2x → a 1ª sem link e a 2ª com 1 `wa.me` seguido de espaço, 1 `commercial.escalated` e etapa `em_qualificacao`. Um 3º pedido sai com `human_request.approved_repeat`, terminando no link e nunca igual à mensagem anterior.
  - crit. 5: "Quero um orçamento" na 1ª mensagem, seguido de coleta → no máximo 1 `before_qualified*`, e `quote_pending` na conclusão é aceito (RNF-09).
  - crit. 6: resposta da IA marcada `failed` e propagada pelo evento `message_updated` (`ScanSolo::ConversationListener.instance.message_updated`, nunca a chamada direta ao `DeliveryReconciler`) → `PeriodSummary` fora de `responded` e dentro de `undelivered`, com 1 nota privada e 1 `ai_reply.delivery_failed`. Outra resposta da IA com status `delivered` pelo mesmo evento → 0 notas e 0 auditorias.
  - crit. 8: `EmailThread.post!` para o lead fora de proposta aprovada → recusa auditada.
  - crit. 10: depois do e-mail de qualificação, 0 `CadenceAttempt` agendadas e 0 follow-ups. Uma resposta válida do comercial (`QuoteReplyJob`/`ReplyProcessor` com bloco CT-04) gera 1 `ProposalVersion` `awaiting_approval`, e `aguardando_artur` fica fora de `ReportBuilder#stalled` após 48 h (`travel_to`).
  - Em toda resposta: exatamente 1 mensagem pública por entrada (RNF-02) e 0 preço (RNF-03).
- **Covers**: RF-01..RF-09, RF-11, RNF-02, RNF-03, RNF-04, RNF-09
- **Tests**: o próprio arquivo.
- **Risk**: Medium. É o setup mais longo (caixa de e-mail e provider de proposta Mock). Basear em `spec/integration/scan_solo/proposta_aprovacao_email_spec.rb` [UNVERIFIED: helpers exatos daquele arquivo].
- **Dependencies**: T08, T09, T10, T11, T12

### T16 — Replay sintético determinístico (RNF-08)
- **Files**: `spec/fixtures/files/replay_correcao_loops/01_area_inferida.json` … `07_resposta_parcial.json` (7 novos), `spec/integration/scan_solo/replay_sintetico_loops_spec.rb` (novo)
- **Change**: 7 conversas fictícias, escritas do zero, cada uma num JSON com `{ "name", "pattern", "stage", "required_fields", "turns": [{ "lead": "...", "model": { "reply", "actions", "asked_fields" } }], "expect_quote_request": bool }`. Padrões, 1 por arquivo:
  - campo obrigatório `inferido`;
  - e-mail só "para envio";
  - "é uma IA?" repetido;
  - pedido de atendente repetido;
  - preço repetido;
  - coleta `em_bloco`;
  - resposta parcial.

  O spec itera os arquivos com `Dir[file_fixture_path/'replay_correcao_loops/*.json']` e roda cada turno pelo `TurnOrchestrator` com `MockLlmProvider` (saídas gravadas, sem LLM real). Asserções no conjunto:
  - (i) 0 mensagens públicas de saída idênticas seguidas;
  - (ii) 0 chaves em `turn.context_snapshot['asked_fields']` já respondidas (`confirmado`/`inferido`/`nao_informado`) antes daquele turno;
  - (iii) 100% das conversas com `expect_quote_request` terminam com `QuoteRequest` criado;
  - (iv) no máximo 1 `before_qualified*` por conversa;
  - (v) 0 preço.

  Dados: nomes genéricos ("Cliente Teste"), `@example.com`, `+5511999999999`, sem texto de conversa real (RNF-04).

  **Local das fixtures** (Assumption A1): fora de qualquer caminho com `scan_solo`, porque `scripts/ralph-test.sh:37-40` passa ao `rspec` todo arquivo sob `*scan_solo*`, e um `.json`/`.yml` ali seria carregado como Ruby. O formato é JSON, não YAML, porque `spec/test_helper.rb:8` declara `fixtures :all`, que varre `spec/fixtures/**/*.yml`.
- **Covers**: RNF-08, RF-10 (AC replay), RF-07, RF-03, RNF-03, RNF-04
- **Tests**: o próprio arquivo, que roda dentro de `./scripts/ralph-test.sh` pelo glob `*scan_solo*` do spec.
- **Risk**: Medium. Fixture mal desenhada pode passar sem exercitar o defeito. Mitigação: cada fixture declara `pattern`, e o spec confere que os 7 padrões obrigatórios estão presentes.
- **Dependencies**: T08, T09

### T17 — Documentação das regras alteradas
- **Files**: `docs/agents/domain_rules.md`
- **Change**:
  - § Commercial escalation gate: nova linha para `human_request_repeated` (pré-qualificado → `:approved`) e nota de que a pergunta de identidade chega ao gate como `commercial_request: false`.
  - § Lead state and qualification: a conclusão exige 0 obrigatório `faltante` (`inferido` conta), e `SATISFIED_STATUSES` não muda.
  - § Audit trail: `ai_reply.delivery_failed` e `quote_email.recipient_refused`. A resposta da IA (`scansolo_origin: 'ai'`) entra nas origens reconciliadas pelo `ConversationListener`.
  - E-mail da caixa de orçamento: trava de destinatário em `EmailThread.post!`.

  O arquivo é gerado por `/ai-context`. A edição manual mantém o doc coerente até a próxima geração, que lerá o código já alterado.
- **Covers**: RF-01, RF-05, RF-06, RF-08, RF-09 (rastreabilidade)
- **Tests**: n/a (revisão do diff)
- **Risk**: Low
- **Dependencies**: T07, T08, T09, T10

### T18 — Gate final: suíte completa, lint e checagens RNF
- **Files**: nenhum arquivo novo. Ajustes pontuais nos specs que a suíte acusar, só para os critérios desta SPEC.
- **Change**: rodar no container:
  - `rubocop --force-exclusion` nos `.rb` tocados.
  - `pnpm eslint` nos `.js`/`.vue` tocados.
  - `./scripts/ralph-test.sh` até ficar verde.
  - `git diff --stat adfaba99b0 -- db/` vazio (RNF-01). A comparação é com a base, porque o Ralph faz 1 commit por fase e um diff contra o HEAD não mostraria migrações já commitadas.
  - `rg -n "@(gmail|hotmail|outlook|yahoo)\.|\+55\d{10,11}" spec/fixtures/files/replay_correcao_loops spec/integration/scan_solo/correcao_loops_qualificacao_spec.rb spec/integration/scan_solo/replay_sintetico_loops_spec.rb` só com o fictício `+5511999999999` (RNF-04).
  - refazer a checagem do overlay `enterprise/`.

  Falha em spec não listado no RNF-07 → investigar a causa antes de editar expectativa. Pela regra geral das fases, um spec que quebra por mudança prevista na SPEC já deveria ter sido atualizado na fase da mudança (ex.: spec de chamador postando sem config publicada, na Phase 2 com T09). Uma falha que chega a T18 indica um caso não mapeado: corrigir aqui e registrar a causa. O agente não faz commit, push nem deploy; o commit por fase é do Ralph.
- **Covers**: RNF-01, RNF-04, RNF-07
- **Tests**: `./scripts/ralph-test.sh` (Ruby ScanSolo + Vitest ScanSolo)
- **Risk**: Medium. Specs não mapeados podem depender do envio sem trava (T09) ou do texto fixo antigo (T08).
- **Dependencies**: T01..T17

## Execution Phases
| Phase | Tasks | Parallel-safe? |
|-------|-------|----------------|
| 1 — Regras puras, textos e prompt | T01, T02, T03, T04, T05, T06 | Sim. Arquivos disjuntos, e só T05 toca `en.yml`. |
| 2 — Serviços de domínio, relatório e front | T07, T09, T10, T11, T12, T13 | Sim. Arquivos disjuntos, e T07 depende só de T03 (fase 1). |
| 3 — Turno (`AttemptRunner`) e specs de integração que ele muda | T08 → T14 | Não. Sequencial: T08 primeiro (depende de T05 e T07, maior risco), T14 depois, porque atualiza `escalacao_filtrada_spec` e `escalacao_comercial_wame_spec`, que T08 muda (revisão 3). |
| 4 — Integração, replay e docs | T15, T16, T17 | Sim. Arquivos disjuntos e todos dependem da fase 3. |
| 5 — Gate final | T18 | Não. Suíte completa por último. |

**Regra geral das fases (revisão 3)**: o Ralph roda `./scripts/ralph-test.sh` ao fim de cada fase e faz 1 commit por fase. Um teste existente que quebra por mudança prevista na SPEC é atualizado **na mesma fase** da mudança, sem remover cobertura (RNF-07). Conferência por fase:
- Phase 1: T01 atualiza `completion_service_spec`/`field_resolver_spec`, e `consumer_consistency_spec` roda sem edição. T04 roda `escalacao_filtrada_spec`/`escalacao_comercial_wame_spec` (fixture "10% de desconto"). T06 atualiza `prompt_builder_spec.rb:214,244`, e `qualificacao_nao_informado_spec` e `qualification_continuity_spec` rodam sem edição.
- Phase 2: os specs de T07, T09, T10, T11, T12 e T13 são atualizados na própria fase, inclusive os de chamadores de `EmailThread.post!` (T09) e o bloco de takeover de `conversation_listener_spec` (T10).
- Phase 3: T08 atualiza `attempt_runner_spec`, e T14 atualiza as 2 specs de integração de escalação.
- Phases 4 e 5: só specs novos e ajustes não mapeados (T18).

## Contracts emitted
| Artifact | Path | RFs covered | Compatibility |
|---|---|---|---|
| OpenAPI 3.1 (delta de `GET /accounts/{account_id}/scan_solo/reports`) | `.spec/features/scansolo-correcao-loops-qualificacao/openapi.yaml` | CT-01 → RF-08 (`summary.undelivered`, `previous.summary.undelivered`, `responded` sem `failed`), RF-11 (`stalled` e `funnel[].stalled` sem `aguardando_artur`), CT-04 preservado | Compatível com `.spec/features/scansolo-relatorios-fonte-unica/openapi.yaml` v1.8.0. `undelivered` é aditivo e opcional (snapshots antigos não têm). As mudanças de semântica de `responded.total` e `stalled` estão sinalizadas, sem mudança de tipo. |
| CT-02 `ai_reply.delivery_failed` / CT-03 `quote_email.recipient_refused` | não emitido | RF-08, RF-09 | São eventos internos de auditoria (`scan_solo_audit_events`), sem superfície async/HTTP. Por instrução, ficam sem AsyncAPI. O payload está definido em T10/T09. |

## Risks
| Risk | Blast radius | Mitigation | Rollback |
|------|-------------|------------|----------|
| R1. A trava do RF-09 recusa um e-mail legítimo: pedido, atualização, aprovação, aviso ou proposta. | Pedidos de orçamento e propostas param de sair, com falha fechada e auditoria. | Os 6 chamadores foram verificados e usam `Mailbox.resolve!` ou `contact.email` com a mesma fonte publicada. Specs de recusa e de envio aprovado, mais a suíte completa (T18). Monitorar `quote_email.recipient_refused` após o deploy. | Reverter o commit de T09. Não há dado a desfazer. |
| R2. RF-05 passa a entregar o link `wa.me` antes de `qualificado`. | Leads pré-qualificados chegam ao Artur. A regra RF-01 da escalação filtrada é substituída para `pedido_humano`. | Aprovação só a partir do 2º pedido real, com identidade excluída. Gate puro testado por matriz, e T14 cobre os demais motivos recusados. | Reverter T03, T07 e T08 (gate, service e texto). As marcas `escalated_to_commercial_at` já gravadas ficam. |
| R3. Conclusão com `inferido` dispara o e-mail ao comercial com dado não confirmado. | E-mails de qualificação mais cedo, com "(a confirmar)". | Comportamento pedido pela SPEC. "(a confirmar)" já existe (`request_email.rb:215`). `SATISFIED_STATUSES` intocado, com `consumer_consistency_spec` como guarda. | Reverter T01. Leads já concluídos não reabrem. |
| R4. `AttemptRunner` com regressão na resposta enviada: texto vazio, link indevido ou 2 mensagens. | Todas as conversas de IA. | Validador e rollback por savepoint inalterados. RNF-02 conferido em T15/T16, spec unitário amplo e Phase 3 só com T08 e T14. | Reverter T08. As outras tasks são independentes dele, exceto o RF-05 aprovado. |
| R5. As regras novas do prompt (T06) mudam o LLM real de formas que o replay sintético não mede. | Qualidade das respostas em produção. | Replay com conversas reais como validação pré-deploy (fora do repo, SPEC RNF-08). Regras curtas e ancoradas nas existentes. | Reverter T06. |
| R6. A semântica de `responded.total` muda e o funil passa a excluir `aguardando_artur`. | Comparação com semanas antigas: snapshot antigo vs live novo. | CT-01 documenta. A UI tolera a ausência de `undelivered`. Os snapshots não são reprocessados (fora de escopo). | Reverter T11/T12/T13. |
| R7. Fixture do replay colocada sob `*scan_solo*` ou em YAML quebra o `ralph-test.sh`. | Gate da suíte inteiro. | Caminho `spec/fixtures/files/replay_correcao_loops/*.json` (A1). T18 roda o script completo. | Mover os arquivos. |
| R8. Com `ai` em `TEMPLATE_ORIGINS` (T10), toda resposta da IA passa pelo `DeliveryReconciler` na criação e em cada atualização nativa. | Todas as respostas da IA: até 2 consultas a mais por evento (`CadenceAttempt` e `ProposalVersion` por `message_id`), sem escrita no sucesso. | Specs de sucesso → 0 notas e 0 auditorias, pelo evento `message_updated` (T10, T15). Os specs de takeover com resposta `ai` (`conversation_listener_spec.rb:179`) seguem verdes. | Reverter a linha do listener. A nota deixa de sair, mas nada fica a desfazer. |

## Open Questions
- OQ-01 — **fechada** (desenvolvedor, 28/12/2026): a pergunta "é uma IA?" nunca conta como pedido de humano, em **todas as etapas**, inclusive `qualificado`. Aplicada em T07 (a), com testes em T07, T08 e T15 (crit. 3). A escada de `qualificado` para pedidos comerciais reais fica igual (RF-11, critério 7).
- OQ-02 — **fechada** (desenvolvedor): criar a variante `human_request.approved_repeat`, com o texto aprovado na revisão 2 (link no fim). Aplicada em T05 e T08 (4). `negotiation.escalation_reply` (escada de `qualificado`) **não** ganha variante, para não mudar o critério 7.
- OQ-03 — **fechada** (desenvolvedor): redação aprovada pelo Leo. As 8 chaves novas de T05 usam exatamente os textos aprovados, e os textos fixos existentes não mudam. Textos fora da lista aprovada: ver `#### Textos para revisão` em T05 (R-01 resolvido na revisão 2, R-02 `BULK.EMPTY`, R-03 regras do prompt).
- OQ-04 — **fechada com a resposta padrão** (revisão 2 do desenvolvedor): a lista de pendências não muda. Contexto (RF-01, e-mail ao comercial): `Quote::RequestEmail::Snapshot` grava `missing_labels` (`snapshot.rb:50`), que inclui obrigatórios `inferido`. O e-mail mostra o valor com "(a confirmar)" e também lista o rótulo em "Pendências". A SPEC só exige "(a confirmar)", então o plano não muda a lista de pendências. Impacto: o comercial vê o campo duas vezes. Mudar exigiria tocar `PendingItems`, fora do escopo atual.
- OQ-05 — **fechada com a resposta padrão** (revisão 2 do desenvolvedor): `Projection` não muda nesta entrega. Contexto (RF-03, lado do modelo): `Projection#eligible_keys` (prompt "Próximos campos elegíveis") ainda lista complementares depois dos obrigatórios, e o modelo pode perguntar 1 obrigatório + 1 complementar (limite de 2). O RF-03 restringe o **fallback**. O passo 4 da ordem (T06) instrui "obrigatório". O plano não altera `Projection`, porque ela é compartilhada com o validador. Impacto: se o critério 1 em produção ainda mostrar complementares perguntados pelo modelo, a correção é filtrar `eligible_keys` em progressiva, numa entrega própria.
- OQ-06 — **fechada com a resposta padrão** (revisão 2 do desenvolvedor): `assunto_orcamento` cobre prazo, sem motivo novo. Contexto (nota da SPEC): o RF-04 cita "prazo", mas não há motivo dedicado. O plano assume que `assunto_orcamento` cobre prazo, porque a regra do prompt manda sinalizar "preço, prazo, cotação, locação ou negociação" com `escalate_to_commercial` (`prompt_builder.rb:61-63`).

## Assumptions
- A1. `scripts/ralph-test.sh:37-40` monta a lista do `rspec` com `find spec -type f -path '*scan_solo*'`, sem filtrar `_spec.rb`. Hoje o único não-spec é `spec/support/scan_solo_docx_fixture.rb`. Por isso as fixtures do replay ficam em `spec/fixtures/files/replay_correcao_loops/` e em JSON, já que `spec/test_helper.rb:8` usa `fixtures :all`, que varre `*.yml`. Verificado.
- A2. `Quote::Mailbox.resolve!(account).recipient` é o `quote_recipient_email` da config publicada (`app/services/scan_solo/quote/mailbox.rb:9,16`). Os chamadores de `EmailThread.post!` são `request_service.rb:57`, `update_service.rb:81`, `approval_request_service.rb:80`, `notifications/email_adapter.rb:12`, `delivery_service.rb:72` e `reply_processor.rb:103`. Só `delivery_service` usa CC (`[commercial_recipient]`). Verificado.
- A3. `Projection#status[:missing_fields]` são os obrigatórios não satisfeitos, `inferido` incluído (`projection.rb:103`), e `eligible_keys` só traz `faltante` (`projection.rb:146-152`). Logo `eligible_keys & missing_fields` são exatamente os obrigatórios `faltante`. Verificado.
- A4. "Parados" do RF-11 é a lista e o contador do relatório (`ReportBuilder`). O filtro `stale` do Kanban (`OpportunityQuery#filter_by_stale`) não muda. Inferido do AC do RF-11, que cita só `ReportBuilder#stalled`.
- A5. `AuditLogger.record!` aceita `subject: Conversation`, porque o subject é polimórfico sem restrição de tipo (`audit_event.rb:25` `belongs_to :subject, polymorphic: true`; só `event_type` e `correlation_id` são validados). Confirmado pelo desenvolvedor (revisão 2) e verificado.
- A6. No fluxo normal, a oportunidade é criada pelo `OpportunityBootstrapService` antes do `AiTurnJob` (`conversation_listener.rb:70,83`). Confirmado pelo desenvolvedor (revisão 2) e verificado. Uma resposta `origin: 'ai'` sem oportunidade não é alcançável, então T10 usa `find_by!` (falha alta), sem guarda nem teste para esse caso. O `opportunity` nil tratado no `AttemptRunner` (`attempt_runner.rb:87,134`) não muda nesta entrega.
- A7. O texto `before_qualified` interpolado com o e-mail publicado é prefixo exato de `before_qualified_ask` (`en.yml:853-854`), então um único `LIKE 'prefixo%'` detecta os dois. Verificado. Se o e-mail publicado mudar entre mensagens, a detecção falha e pode sair 1 texto a mais, o que é aceito.
- A8. Overlay `enterprise/` sem nenhuma referência a ScanSolo. Verificado no HEAD `4c1c7b2a37`, a refazer em T18.
- A9. Sem migração: todas as mudanças usam colunas existentes (`messages.status`, `scan_solo_audit_events.payload` jsonb, `lead_state.fields`). Verificado contra a SPEC (RNF-01). A checagem compara com a base `adfaba99b0` (`git diff --stat adfaba99b0 -- db/` vazio), porque o Ralph commita cada fase.
- A11. `drop_promised_contact!` não existe no HEAD; é criado em T08. O retorno antecipado de `reply_before_qualified!` (`attempt_runner.rb:224`) e a remoção do placeholder em `resolve_commercial_link!` (`attempt_runner.rb:251`) foram verificados (revisão 3).
- A12. `CONTINUITY_RULES` tem 8 regras (`prompt_builder.rb:37-48`): negociação em `[-2]` e `nao_informado` em `[-1]`. As expectativas de posição estão em `prompt_builder_spec.rb:213-215,243-253` e `qualificacao_nao_informado_spec.rb:133-134`. Verificado (revisão 3).
- A10. `ConversationListener::TEMPLATE_ORIGINS` (`conversation_listener.rb:38`) não inclui `ai`, e `reconcile_delivery` (`conversation_listener.rb:56-60`) é o único caminho do evento `message_updated` até o `DeliveryReconciler`. Verificado (revisão 2). Coberto em T10.
