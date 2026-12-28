# SPEC: scansolo-correcao-loops-qualificacao

## Metadata
- Source: developer description via /plan (`.spec/inputs/scansolo-correcao-loops-qualificacao.md`, confirmado sem edições)
- Service: ss-aiagentsystem (Chatwoot CE + camada `ScanSolo::`)
- Tier: complete
- Version: 1.3 (revisão 3 de 28/12/2026: commit por fase é do Ralph, RNF-01 compara com `adfaba99b0`, regra de ordem em `CONTINUITY_RULES`). 1.2: revisão 2 de 28/12/2026: RF-08 pelo evento `message_updated`, origem `ai` no listener, sucesso sem nota/auditoria). 1.1: clarifier resolve 28/12/2026 (Q-01 B, Q-02 A, Q-03 A, Q-04 fixtures sintéticas)
- Base: `adfaba99b0` (= produção em 28/12/2026)
- Architecture references: `AGENTS.md`, `docs/agents/architecture.md`, `docs/agents/domain_rules.md`
- Referência não autoritativa: `.spec/inputs/scansolo-correcao-loops-ref.patch` (protótipo validado em simulador; cada ponto conferido contra o código abaixo)
- Specs relacionadas (contexto): `.spec/features/scansolo-escalacao-filtrada/`, `.spec/features/scansolo-escalacao-comercial-wame/`, `.spec/features/scansolo-agent-lead-state/`

## Context

A leitura de produção de 28/12/2026 (113 leads) mostrou cinco defeitos na qualificação e no relatório, todos confirmados no código do commit base:

1. **Campo inferido trava a conclusão.** `FieldResolver::SATISFIED_STATUSES = %w[confirmado nao_informado]` (verified at `app/services/scan_solo/qualification/field_resolver.rb:105`) e a conclusão exige `missing_labels.empty?` (verified at `app/services/scan_solo/lead_state/completion_service.rb:65`). Já `Projection#eligible_keys` só oferece campos `faltante` (verified at `app/services/scan_solo/lead_state/projection.rb:146-152`). Um obrigatório `inferido` não conclui e nunca é perguntado (3 leads).
2. **E-mail no campo errado.** O modelo grava `email_envio_proposta` (verified at `field_resolver.rb:59`) e o obrigatório `email` fica `faltante` (2 leads).
3. **Interrogatório de complementares.** `eligible_keys` inclui os complementares `faltante` quando não há obrigatório faltante, e o fallback `scan_solo.qualification.fallback_reply.ask` (verified at `config/locales/en.yml:881`) pergunta um por mensagem. Um lead recebeu 15 perguntas e outro, 12.
4. **Texto fixo de valores repetido.** Antes de `qualificado`, todo `escalate_to_commercial` vira `etapa_nao_qualificada` (`EscalationGate.decide`, `domain_rules.md` § Commercial escalation gate) e `AttemptRunner#reply_before_qualified!` (verified at `app/services/scan_solo/ai_turn/attempt_runner.rb:222`) troca a resposta por `scan_solo.commercial.email_first.before_qualified_ask` (verified at `config/locales/en.yml:854`), sem limite e sem olhar o motivo. Foram 29 mensagens em 15 leads desde 17/11, inclusive para pedidos de atendente, perguntas sobre IA e respostas de coleta.
5. **Falha de entrega invisível.** `PeriodSummary` conta como respondido o lead cuja única resposta tem `messages.status = failed` (enum `failed: 3`, verified at `app/models/message.rb:105`; SQL sem filtro de status em `app/services/scan_solo/reports/period_summary.rb:30-50`).

Somam-se três ajustes de regra. Primeiro, uma trava explícita de destinatário no envio de e-mail da caixa de orçamento (`ScanSolo::Quote::EmailThread.post!`, verified at `app/services/scan_solo/quote/email_thread.rb:26`). Hoje ela existe só por convenção, e a correção do bloco de resposta vai para `message.sender.email` (verified at `app/services/scan_solo/quote/reply_processor.rb:104`). Segundo, a mudança do rótulo comercial `aguardando_artur` (verified at `app/services/scan_solo/reports/commercial_status.rb:12,34`) para "Entregue ao comercial". Terceiro, a ordem de decisão do turno.

**Regras de arquitetura que esta SPEC respeita** (fontes: `docs/agents/architecture.md`, `docs/agents/domain_rules.md`, `AGENTS.md`):
- Controllers validam e delegam; o listener só roteia e delega escritas; jobs não tomam decisão de negócio. Toda regra fica em `app/services/scan_solo/` (`architecture.md` § Layer responsibilities).
- O Vue não classifica `commercial_status`: o valor vem do servidor (`architecture.md`). Só rótulos mudam no front.
- `LeadState::Writer` é o único escritor do estado do lead. `Pipeline::StageTransitionService` é o único caminho de mudança de etapa. `Commercial::EscalationGate` é puro (sem escrita, sem LLM, sem HTTP) (`domain_rules.md`).
- A auditoria passa por `ScanSolo::AuditLogger.record!` (`domain_rules.md` § Audit trail). Exceções customizadas ficam em `lib/custom_exceptions/` (`AGENTS.md` § Code Style).
- A regra de elegibilidade e exclusividade é aplicada no ponto de entrada compartilhado mais cedo, sem guardas repetidas a jusante (`AGENTS.md` § General Guidelines). Por isso a trava de destinatário fica em `EmailThread.post!`, o ponto único de envio.
- i18n: só `config/locales/en.yml` e `app/javascript/dashboard/i18n/locale/en/scansolo.json` (`AGENTS.md` § Translations).
- Overlay `enterprise/`: `rg -n "scan_solo|ScanSolo" enterprise` não retorna nada. Nenhum arquivo tocado tem contraparte no overlay. A checagem deve ser refeita no PLAN (`AGENTS.md` § Enterprise Edition Notes).

**Achados do protótipo conferidos contra o código:**
- `consumer_consistency_spec` (verified at `spec/services/scan_solo/qualification/consumer_consistency_spec.rb:120,181`) proíbe a `QualificationFieldAction` de ler `['status']`. Por isso a verificação de "campo respondido" do RF-02 pertence ao `LeadState::Writer`.
- O espelhamento nativo já não sobrescreve um `contact.email` presente (`native_already_present`, verified at `app/services/scan_solo/actions/qualification_field_action.rb:134-135`).
- O e-mail da proposta já sai para `opportunity.contact.email` com `cc: [commercial_recipient]` e `scansolo_origin = proposal_email` (verified at `app/services/scan_solo/proposal/delivery_service.rb:21,72-75`). É esse o comportamento que o RF-09 trava.
- "(a confirmar)" para `inferido` já existe no e-mail de solicitação (verified at `app/services/scan_solo/quote/request_email.rb:215`, `config/locales/en.yml:714`).
- `qualificado` não tem cadência: `StageEntryEnroller::STAGES = %w[novo_lead em_contato em_qualificacao proposta_enviada]` (verified at `app/services/scan_solo/cadence/stage_entry_enroller.rb:9`). `Proposal::SuccessHandler` move para `proposta_enviada` (verified at `app/services/scan_solo/proposal/success_handler.rb:37`).
- A resposta da IA sai com `scansolo_origin = 'ai'` (verified at `app/services/scan_solo/ai_turn/response_sender.rb:52`). `collection_offer_instructed` é gravado como oferta feita pelo `ResponseSender` (verified at `response_sender.rb:68`).
- `PRICE_PATTERN = /r\$\s?\d|\b\d+([.,]\d{2})?\s?reais\b/i` (verified at `app/services/scan_solo/ai_turn/output_validator.rb:48`) não barra desconto percentual.

## AS IS — Estado atual

```mermaid
flowchart TD
  Lead["Lead (WhatsApp)"] -->|mensagem| Orch["TurnOrchestrator"]
  Orch -->|resposta + ações| Runner["AttemptRunner"]
  Runner -->|qualification_field| QFA["QualificationFieldAction"]
  QFA -->|grava campo| Writer["LeadState::Writer"]
  Runner -->|após ações| Completion["CompletionService"]
  Completion -->|"exige confirmado ou nao_informado"| Resolver["FieldResolver"]
  Runner -->|escalate_to_commercial| EscSvc["Commercial::EscalationService"]
  EscSvc -->|decide| Gate["EscalationGate"]
  Gate -->|"antes de qualificado: etapa_nao_qualificada"| Runner
  Runner -->|"etapa_nao_qualificada: texto fixo sem limite"| FixedText["email_first.before_qualified_ask"]
  Runner -->|"fallback: 1 campo elegível, inclusive complementar"| Projection["LeadState::Projection"]
  Runner -->|valida| Validator["OutputValidator"]
  Validator -->|envia| Sender["ResponseSender"]
  Sender -->|"scansolo_origin ai"| Msg[("messages")]
  Msg -->|status failed| Reconciler["DeliveryReconciler"]
  Msg -->|"conta respondido sem olhar status"| Summary["Reports::PeriodSummary"]
  ReplyProc["Quote::ReplyProcessor"] -->|"correção para o remetente"| Thread["Quote::EmailThread.post!"]
  Delivery["Proposal::DeliveryService"] -->|"To contato, CC comercial"| Thread
  Thread -->|"sem trava de destinatário"| Mail[("e-mail")]
  Status["Reports::CommercialStatus"] -->|aguardando_artur| UI["Dashboard: Aguardando o Artur"]
```

Legenda: no turno atual, a conclusão exige todos os obrigatórios `confirmado`/`nao_informado`. O gate devolve `etapa_nao_qualificada` para qualquer pedido comercial antes de `qualificado`, e o `AttemptRunner` aplica o texto fixo de valores sem limite. O relatório não olha o status de entrega e o envio de e-mail da caixa de orçamento não tem trava de destinatário.

## TO BE — Estado proposto

```mermaid
flowchart TD
  Lead["Lead (WhatsApp)"] -->|mensagem| Orch["TurnOrchestrator"]
  Orch -->|"resposta + ações, ordem RF-10 (alterado)"| Runner["AttemptRunner (alterado)"]
  Runner -->|qualification_field| QFA["QualificationFieldAction (alterado)"]
  QFA -->|"email_envio_proposta preenche email vazio"| Writer["LeadState::Writer (alterado)"]
  Runner -->|após ações| Completion["CompletionService (alterado)"]
  Completion -->|"conclui sem obrigatório faltante"| Resolver["FieldResolver (alterado)"]
  Runner -->|escalate_to_commercial| EscSvc["Commercial::EscalationService (alterado)"]
  EscSvc -->|"pergunta sobre IA não conta"| NEW_Identity["Pergunta de identidade (novo)"]
  EscSvc -->|"2º pedido_humano"| Gate["EscalationGate (alterado)"]
  Gate -->|"approved antes de qualificado"| Runner
  Runner -->|"preço ou negociação, 1x por conversa"| FixedText["email_first.before_qualified*"]
  Runner -->|"texto fixo repetido sai como variante"| NEW_Variant["Variantes dos textos fixos (novo)"]
  Runner -->|"fallback: só obrigatórios"| Projection["LeadState::Projection"]
  Runner -->|valida| Validator["OutputValidator (alterado: desconto %)"]
  Validator -->|envia| Sender["ResponseSender"]
  Sender -->|"scansolo_origin ai"| Msg[("messages")]
  Msg -->|status failed| Reconciler["DeliveryReconciler (alterado)"]
  Reconciler -->|"1 nota privada + 1 auditoria"| NEW_Note["ai_reply.delivery_failed (novo)"]
  Msg -->|"respondido exclui failed"| Summary["Reports::PeriodSummary (alterado)"]
  Summary -->|"undelivered.total"| NEW_Kpi["KPI resposta não entregue (novo)"]
  ReplyProc["Quote::ReplyProcessor (alterado)"] -->|"correção para o destinatário publicado"| Thread["Quote::EmailThread.post! (alterado)"]
  Delivery["Proposal::DeliveryService"] -->|"To contato, versão aprovada"| Thread
  Thread -->|"destino fora da regra"| NEW_Lock["quote_email.recipient_refused (novo)"]
  Thread -->|destino permitido| Mail[("e-mail")]
  Status["Reports::CommercialStatus"] -->|aguardando_artur| UI["Dashboard: Entregue ao comercial (alterado)"]
```

Legenda: `CompletionService`/`FieldResolver` realizam RF-01 e RF-03. `QualificationFieldAction`/`LeadState::Writer` realizam RF-02. `AttemptRunner`, os textos `email_first.before_qualified*`, as variantes e o `OutputValidator` realizam RF-03, RF-04, RF-07 e RF-10. `EscalationService`, a pergunta de identidade e o `EscalationGate` realizam RF-05 e RF-06. `DeliveryReconciler`, `PeriodSummary` e o KPI realizam RF-08/UI-02/CT-01/CT-02. `EmailThread.post!` e `ReplyProcessor` realizam RF-09/CT-03. O rótulo do dashboard realiza RF-11/UI-01/UI-03.

## Scope
- **In**:
  - Conclusão da qualificação com obrigatório `inferido` e "(a confirmar)" no e-mail ao comercial (RF-01).
  - `email_envio_proposta` `confirmado` satisfazendo `email` vazio (RF-02).
  - `aguardando_artur` fora da lista "Parados" e do contador `stalled` (RF-11).
  - Replay sintético determinístico na suíte (RNF-08). Replay com conversas reais: fora (validação pré-deploy, fora do repo).
  - Fim do interrogatório de complementares no fallback (RF-03).
  - Limite e motivo do texto fixo de valores (RF-04).
  - Pedido de pessoa antes de `qualificado`: 1º pedido tenta a coleta, 2º encaminha. Isso altera a regra RF-01 da escalação filtrada (RF-05).
  - Pergunta "é uma IA/pessoa?" (RF-06).
  - Nenhum texto fixo idêntico duas vezes seguidas (RF-07).
  - Falha de entrega da IA no relatório e em nota privada (RF-08).
  - Trava de destinatário em `EmailThread.post!` (RF-09).
  - Ordem de decisão do turno (RF-10).
  - Rótulo "Entregue ao comercial" e regressão do fluxo pós-qualificação (RF-11).
- **Out**:
  - Templates Meta, cadências, Fatia 3 e Fatia 4b.
  - Migrações de banco: nenhuma.
  - Correção automática de leads antigos.
  - Reprocessamento de snapshots semanais já salvos.
  - Reenvio automático de resposta não entregue.
  - O agente não faz commit, push nem deploy; o commit por fase é do Ralph.

## RIGID (Non-Negotiable)

### Functional Requirements

- RF-01 [State-Driven]: ENQUANTO a qualificação estiver `em_andamento`, o sistema DEVE concluí-la ao fim da tentativa de turno em que nenhum campo obrigatório publicado estiver `faltante`. Um obrigatório `inferido` com valor conta como respondido para a conclusão. O conjunto de status que "satisfazem" um campo para os demais consumidores (`confirmado`, `nao_informado`) NÃO DEVE mudar. O valor `inferido` DEVE sair no e-mail ao comercial seguido de "(a confirmar)". Uma lista vazia de obrigatórios NUNCA conclui.
  - AC: com 9 obrigatórios respondidos e `area` `inferido`, a tentativa conclui (`concluida`), a etapa vai para `qualificado`, é criado exatamente 1 pedido de orçamento e o e-mail mostra o valor de `area` com "(a confirmar)" (critério 1).
  - AC: com 1 obrigatório `faltante`, a tentativa não conclui e não grava nenhum evento de auditoria de conclusão.
  - AC: a suíte `consumer_consistency_spec` continua verde sem alteração das expectativas sobre `inferido` não satisfazer.

- RF-02 [Conditional]: SE uma chamada de `qualification_field` aceitar `email_envio_proposta` com status `confirmado` E o campo `email` do estado do lead não tiver valor (`confirmado`/`inferido`), ENTÃO o sistema DEVE gravar o mesmo valor em `email` com status `confirmado` e espelhá-lo no `contact.email` pela regra atual de espelhamento nativo, que nunca sobrescreve um `contact.email` presente. Um `email_envio_proposta` `inferido` NÃO DEVE preencher `email` nem `contact.email`: o `email` segue `faltante` e o agente o pergunta. Um `email` informado na mesma chamada DEVE prevalecer. Um `email` já preenchido NUNCA DEVE ser sobrescrito.
  - AC: e-mail informado só "para envio" (`email_envio_proposta` `confirmado`) → `email` fica com o mesmo valor, `contact.email` recebe o valor e a qualificação conclui quando os demais obrigatórios estão respondidos (critério 2).
  - AC: chamada com `email_envio_proposta = A` e `email = B` → `email = B` e `contact.email = B`.
  - AC: `email` já preenchido com B e nova chamada só com `email_envio_proposta = A` → `email` continua B.
  - AC: chamada só com `email_envio_proposta = A` `inferido` e `email` vazio → `email` continua `faltante`, `contact.email` não muda e a qualificação não conclui por esse campo.

- RF-03 [State-Driven]: ENQUANTO houver complementar `faltante` e nenhum obrigatório `faltante`, a qualificação DEVE concluir no mesmo turno (RF-01). A resposta de fallback NUNCA DEVE perguntar um campo complementar. Em `em_bloco`, o fallback DEVE perguntar todos os pendentes relevantes somente no turno que inicia o bloco. Nos turnos seguintes, só os obrigatórios faltantes. O valor de um complementar informado espontaneamente pelo lead DEVE continuar sendo gravado.
  - AC: critério 1 → 0 perguntas sobre campos complementares na conversa.
  - AC: fallback com só complementares `faltante` → `asked_fields = []` e a resposta é `scan_solo.qualification.fallback_reply.generic` (ou o texto de conclusão, se concluída).
  - AC: lead informa um complementar sem ser perguntado → o campo é gravado no estado do lead.

- RF-04 [Unwanted]: SE o lead estiver antes de `qualificado` E o gate decidir `etapa_nao_qualificada`, ENTÃO o texto fixo `scan_solo.commercial.email_first.before_qualified` ou `before_qualified_ask` só DEVE substituir a resposta do modelo quando as três condições valerem:
  - (a) o motivo é de preço, prazo ou negociação (`assunto_orcamento`, `negociacao`, `duvida_proposta` ou `negotiation_requested`);
  - (b) nenhum desses textos já saiu na conversa;
  - (c) o turno não é o que oferece a lista de coleta (`collection_offer_instructed`) com resposta do modelo.

  Nos demais casos DEVE valer a resposta do modelo, com as guardas atuais (sem preço, sem link não autorizado). Se a resposta do modelo anunciar o contato comercial que o gate recusou, ela NÃO DEVE sair incompleta: DEVE ser trocada por texto fixo que não promete o contato.
  - AC: "Quero um orçamento" na 1ª mensagem → a coleta continua e, na conversa inteira, sai no máximo 1 mensagem com o texto `email_first.before_qualified*` (critério 5).
  - AC: motivo `duvida_sem_resposta` ou `pedido_humano` antes de `qualificado` → a resposta enviada não contém o texto `email_first.before_qualified*`.
  - AC: turno com `collection_offer_instructed` e resposta do modelo → a resposta enviada é a do modelo.
  - AC: o `OutputValidator` barra como preço "10% de desconto", "10 % desconto" e "desconto de 10".

- RF-05 [Event-Driven]: QUANDO o lead em `novo_lead`, `em_contato` ou `em_qualificacao` fizer um pedido explícito de pessoa (`pedido_humano`), o sistema DEVE agir conforme o número do pedido:
  - 1º pedido (nenhuma recusa anterior de `pedido_humano` com `etapa_nao_qualificada` na oportunidade, descontadas as perguntas de identidade do RF-06): responder com transparência que é o especialista virtual e tentar a coleta uma vez, sem link, sem marca de escalação e sem texto de valores.
  - 2º pedido ou seguinte: aprovar o encaminhamento ao comercial pelo caminho atual (link `wa.me` do número publicado, marca `escalated_to_commercial_at`/`escalation_reason = pedido_humano` e e-mail de aviso `commercial.escalated`), com texto próprio que não fala de valores, sem mudar a etapa.

  Este requisito substitui, só para `pedido_humano`, o RF-01 de `.spec/features/scansolo-escalacao-filtrada/SPEC.md`. Os demais motivos antes de `qualificado` seguem recusados.
  - AC: "Falar com atendente" duas vezes em `em_qualificacao` → 1ª resposta sem link e com 0 eventos `commercial.escalated`; 2ª resposta com exatamente 1 link `wa.me`, 1 evento `commercial.escalated`, `escalation_reason = pedido_humano` e etapa `em_qualificacao` (critério 4).
  - AC: o texto do 2º pedido não contém o texto `email_first.before_qualified*` nem valores.
  - AC: o gate continua puro: para `qualificado`/`proposta_enviada`/`negociacao`, a matriz de `domain_rules.md` § Commercial escalation gate fica inalterada.

- RF-06 [Unwanted]: SE a mensagem do lead perguntar se fala com uma IA, robô, bot ou pessoa, sem pedir uma pessoa, ENTÃO o sistema NÃO DEVE tratá-la como pedido de pessoa nem como pedido comercial, mesmo que o modelo a sinalize como `pedido_humano`. O agente DEVE responder que é o especialista virtual da ScanSOLO. "ia" usado como verbo (por exemplo, "a obra ia começar") NÃO DEVE ser lido como pergunta de identidade.
  - AC: "Estou conversando com inteligência artificial?" duas vezes → 2 respostas que se identificam como especialista virtual, 0 textos `email_first.before_qualified*`, 0 links e 0 eventos `commercial.escalated` (critério 3).
  - AC: "Falar com atendente", "Quero falar com uma pessoa, não com robô" e "Posso falar com um humano?" continuam contando como pedido de pessoa. "A obra ia começar amanhã" não é pergunta de identidade.

- RF-07 [Unwanted]: SE o texto fixo escolhido para a resposta for idêntico ao conteúdo da última mensagem pública de saída da conversa, ENTÃO o sistema DEVE enviar a variante desse texto. Todo texto fixo que pode se repetir em turnos seguidos DEVE ter 1 variante com conteúdo diferente: `qualification.fallback_reply.{concluded,ask,generic}` e `commercial.email_first.quote_pending`.
  - AC: em qualquer conversa, nenhuma mensagem pública de saída gerada por texto fixo tem conteúdo igual ao da mensagem pública de saída imediatamente anterior.
  - AC: o último envio foi `fallback_reply.ask` com campo X e o fallback escolhe de novo `ask` com X → sai a variante.

- RF-08 [Event-Driven]: QUANDO uma resposta pública com `scansolo_origin = 'ai'` passar a `status = failed`, o sistema DEVE criar exatamente 1 nota privada na conversa do lead com o erro do provedor (truncado em 200 caracteres) e 1 auditoria `ai_reply.delivery_failed`, de forma idempotente por mensagem e sem reenviar. O gatilho DEVE ser o evento `message_updated` em produção: a resposta com origem `ai` DEVE chegar ao reconciliador de entrega pelo mesmo caminho das origens de template, sem mudar o comportamento dessas origens. Resposta `ai` com status de sucesso (`sent`, `delivered`, `read`) NÃO DEVE gerar nota nem auditoria. O resumo do período DEVE contar como "respondido" só o lead que tem ao menos 1 resposta pública de saída, posterior à 1ª entrada, com status diferente de `failed`. O lead cujas respostas posteriores à 1ª entrada são todas `failed` DEVE ser contado em "resposta não entregue" (CT-01).
  - AC: lead cuja única resposta da IA está `failed` → não conta em `responded.total` e conta em `undelivered.total` (critério 6).
  - AC: lead com 1 resposta `failed` e depois 1 entregue → conta em `responded.total` e não conta em `undelivered.total`.
  - AC: o reconciliador processa 2 vezes a mesma mensagem `failed` → exatamente 1 nota privada e 1 auditoria `ai_reply.delivery_failed`.
  - AC: resposta `ai` atualizada para `failed` e disparo do evento `message_updated` (sem chamar o reconciliador diretamente) → exatamente 1 nota privada e 1 auditoria `ai_reply.delivery_failed`.
  - AC: resposta `ai` atualizada para `sent`, `delivered` ou `read` com disparo de `message_updated` → 0 notas privadas e 0 auditorias `ai_reply.delivery_failed`.
  - AC: mensagens com as origens de template existentes atualizadas via `message_updated` → mesmo resultado de antes da mudança.
  - AC: o tempo até a 1ª resposta ignora respostas `failed`.

- RF-09 [Unwanted]: SE `ScanSolo::Quote::EmailThread.post!` for chamado com destino fora da regra, ENTÃO o sistema DEVE falhar fechado: registrar 1 auditoria `quote_email.recipient_refused`, levantar uma exceção customizada e não criar nenhuma mensagem nem enviar e-mail. Os destinos permitidos são:
  - (a) To = `quote_recipient_email` publicado e CC vazio;
  - (b) com `scansolo_origin = proposal_email` e uma versão de proposta com `approved_at` preenchido (aprovação humana): To = `contact.email` da oportunidade dessa versão e CC exatamente igual ao `quote_recipient_email` publicado, como hoje.

  A correção do bloco de resposta (`ReplyProcessor`) DEVE ir para o `quote_recipient_email` publicado, não para o remetente da resposta.
  - AC: tentativa de e-mail para o lead com origem diferente de `proposal_email`, ou com versão sem `approved_at` → exceção, 0 mensagens criadas, 1 auditoria `quote_email.recipient_refused` (critério 8).
  - AC: e-mail ao comercial com CC não vazio → recusado da mesma forma.
  - AC: o payload da auditoria não contém endereço de e-mail.
  - AC: o e-mail da proposta aprovada sai com To = `contact.email` e CC = [`quote_recipient_email`], como antes.
  - AC: a correção do bloco sai para o `quote_recipient_email` publicado.

- RF-10 [Event-Driven]: QUANDO o sistema montar a resposta de um turno de qualificação, ele DEVE seguir esta ordem de decisão:
  1. responder a pergunta atual do lead;
  2. atender o pedido de pessoa (RF-05);
  3. tratar a dúvida sem resposta na base;
  4. perguntar 1 obrigatório `faltante` (todos os pendentes relevantes só no turno que inicia `em_bloco`);
  5. sem obrigatório faltante, concluir e encerrar a coleta.

  A ordem DEVE estar nas instruções do modelo. O fallback NUNCA DEVE pular para o passo 4 com um campo complementar.
  - AC: o prompt do turno contém a regra de ordem com os 5 passos na sequência acima.
  - AC: no replay sintético do critério 9 (RNF-08), 0 campos são perguntados de novo depois de respondidos e todos os leads completos terminam com pedido criado.

- RF-11 [State-Driven]: ENQUANTO a oportunidade estiver em `qualificado` com o pedido de orçamento enviado e aberto, o sistema DEVE manter o comportamento atual:
  - sem cadência e sem follow-up do agente;
  - pedido aberto para a resposta do comercial;
  - resposta válida do comercial → geração da proposta para aprovação → após aprovação e envio, `Proposal::SuccessHandler` move para `proposta_enviada` e inscreve na cadência;
  - escada "e-mail primeiro → link" de `qualificado` inalterada.

  O status comercial `aguardando_artur` (valor de API inalterado) DEVE ser exibido como "Entregue ao comercial". `handled_manually` só DEVE ser usado quando a proposta foi de fato enviada por fora.
  - AC: em `qualificado` com pedido enviado, a escada e-mail primeiro → link produz as mesmas respostas, contadores e eventos de antes (critério 7).
  - AC: e-mail de qualificação enviado → 0 tentativas de cadência agendadas e 0 follow-ups. Uma resposta posterior válida do comercial gera 1 versão de proposta `awaiting_approval` (critério 10).
  - AC: "0 pendências do agente" (critério 10): um lead com status comercial `aguardando_artur`, mesmo parado há mais de 48 h, NÃO DEVE aparecer na lista "Parados" do relatório nem ser contado no contador `stalled` do funil (`ReportBuilder#stalled`). Os demais motivos de parado seguem como hoje.
  - AC: a lista em massa `HANDLED_MANUALLY.BULK.TITLE` passa a "Pedidos entregues ao comercial" e o texto vazio correspondente (`HANDLED_MANUALLY.BULK.EMPTY`) não cita mais "o Artur" (só texto; a ação em massa não muda).

### UI Requirements

- UI-01 [Event-Driven]: QUANDO o dashboard exibir o status comercial `aguardando_artur` (Kanban, detalhe da oportunidade, filtro do Kanban, relatório), o rótulo DEVE ser "Entregue ao comercial" (`SCANSOLO.COMMERCIAL_STATUS.AGUARDANDO_ARTUR`, verified at `app/javascript/dashboard/i18n/locale/en/scansolo.json:715`). A chave e o valor de API não mudam.
  - AC: nenhuma tela de pipeline ou de relatório renderiza "Aguardando o Artur" para esse status.
- UI-02 [Optional]: ONDE o resumo do período trouxer `undelivered`, o relatório DEVE exibir o KPI "Leads com resposta não entregue" com o valor atual e o anterior. SE o resumo (snapshot semanal antigo) não trouxer `undelivered`, ENTÃO o KPI DEVE exibir o texto de indisponível já existente (`SCANSOLO.COMMON.NOT_AVAILABLE`) sem erro de renderização.
  - AC: snapshot sem `undelivered` → a tela renderiza o KPI com o texto de indisponível e 0 erros no console.
- UI-03 [Event-Driven]: QUANDO o relatório listar o motivo `aguardando_artur`, o motivo DEVE ser "Entregue ao comercial" e a ação sugerida DEVE ser "Nenhuma: atendimento com o comercial" (`SCANSOLO.REPORTS.STALL_REASONS/SUGGESTED_ACTIONS.AGUARDANDO_ARTUR`, verified at `scansolo.json:779,791`). Como RF-11 tira esse status da lista "Parados", os rótulos valem onde o motivo ainda for exibido (inclusive snapshots antigos).
  - AC: nenhuma linha do relatório com esse motivo exibe "Cobrar resposta do Artur".
  - AC: nenhuma tela de relatório ou pipeline exibe "Pedidos aguardando o Artur" (título da lista em massa renomeado, RF-11).

### Contracts

- CT-01 (alterado): o corpo do relatório (`ReportBuilder`, endpoint de relatórios e payload do snapshot semanal) ganha `summary.undelivered = { total: Integer }` e `previous.summary.undelivered = { total: Integer }`. `summary.responded.total` passa a excluir os leads sem resposta entregue (RF-08). A lista e o contador `stalled` passam a excluir oportunidades com status comercial `aguardando_artur` (RF-11). Snapshots salvos antes desta mudança não têm a chave `undelivered` e podem conter `aguardando_artur` em `stalled`; ficam como estão, e os consumidores DEVEM tolerar ambos. Nenhum outro campo muda.
- CT-02 (novo): evento de auditoria `ai_reply.delivery_failed`, com `subject = PipelineOpportunity` e `payload = { message_id: Integer, external_error: String }`, 1 por mensagem.
- CT-03 (novo): evento de auditoria `quote_email.recipient_refused`, com `subject = Conversation` (thread de e-mail) e `payload = { origin: String|null }`, sem endereço de e-mail. `EmailThread.post!` levanta exceção customizada de `lib/custom_exceptions/scan_solo.rb` antes de criar qualquer mensagem.
- CT-04 (inalterado, preservado): valores de `commercial_status` (`nao_encaminhado aguardando_artur resposta_recebida proposta_em_aprovacao proposta_enviada proposta_enviada_manual escalado_wa`, verified at `app/services/scan_solo/reports/commercial_status.rb:10-18`) e `ESCALATION_REASONS` (verified at `app/models/scan_solo/pipeline_opportunity.rb:37`) não mudam.

### Non-Functional Requirements

- RNF-01: 0 migrações de banco. `git diff --stat adfaba99b0 -- db/` vazio.
- RNF-02: exatamente 1 resposta pública externa por evento de entrada do lead (sem mensagem extra por variante, recusa ou nota).
- RNF-03: nenhum preço inventado: 0 respostas com valor em reais ou desconto percentual antes de `qualificado` nos testes de turno e no replay.
- RNF-04: repo público. 0 telefones, e-mails reais ou nomes de clientes em SPEC, fixtures, specs e no replay sintético. Nenhum texto de conversa real entra no repositório. Payloads de auditoria novos sem endereço de e-mail (CT-03).
- RNF-05: o relatório ganha no máximo 1 consulta SQL por período para `undelivered`, e o número de consultas não cresce com a quantidade de leads.
- RNF-06: leads antigos não são corrigidos automaticamente: 0 escritas em oportunidades existentes fora de um turno ou ação disparada pelo próprio fluxo.
- RNF-07: a suíte completa `./scripts/ralph-test.sh` (verified at `scripts/ralph-test.sh`) termina verde. Os testes que mudam por decisão desta SPEC (`completion_service`, `attempt_runner`, `escalacao_filtrada`, `escalacao_comercial_wame`, `email_thread`, `period_summary`, `report_builder` (contador `stalled`) e os de tela com "Aguardando o Artur") são atualizados para os novos critérios, sem remoção de cobertura.
- RNF-08 (critério 9, reescrito): replay **sintético** determinístico. De 6 a 8 conversas fictícias, escritas para esta entrega, versionadas como fixtures com as saídas do modelo gravadas (resposta e ações por turno), executadas por um spec determinístico que roda dentro de `./scripts/ralph-test.sh` (sem chamada ao LLM real). O conjunto DEVE cobrir, ao menos 1 conversa cada, os padrões de falha da entrada: campo obrigatório `inferido`, e-mail só "para envio", "é uma IA?" repetido, pedido de atendente repetido, preço repetido, coleta `em_bloco` e resposta parcial. Resultado exigido no conjunto: 0 loops (0 textos fixos idênticos seguidos e 0 campos já respondidos perguntados de novo), 0 campos repetidos e 100% das conversas com obrigatórios completos terminam com pedido de orçamento criado. As fixtures NÃO DEVEM conter nem derivar de texto de conversa real (RNF-04). O replay com conversas reais fica fora do repositório e fora desta entrega, como validação antes do deploy.
- RNF-09: "texto de valores" (critério 5) = só `scan_solo.commercial.email_first.before_qualified` e `before_qualified_ask`, no máximo 1 por conversa, e apenas antes de `qualificado`. `email_first.quote_pending` (enviado ao concluir) e `quote_sent` (pós-qualificação) ficam fora do limite; no critério 5, 1 `before_qualified*` seguido de 1 `quote_pending` na conclusão é aceito.

## FLEXIBLE (Implementation Suggestions)
- RF-01: não ampliar `FieldResolver::SATISFIED_STATUSES`. Criar `unanswered_labels` (obrigatórios `faltante`) e usá-lo em `CompletionService` e em `proposal_gate_missing_labels` quando a qualificação estiver `concluida`.
- RF-02: `LeadState::Writer#answered?(key)` (status `confirmado`/`inferido`). Em `QualificationFieldAction`, registrar o `email_envio_proposta` aceito com status `confirmado` e, depois de todos os pares, preencher `email` via `write_state_field`, que já espelha no contato sem sobrescrever.
- RF-03/RF-10: em `AttemptRunner#email_first_keys`/`fallback_keys`, usar `eligible_keys & missing_fields` (obrigatórios). Para `em_bloco`, usar `relevant_pending_keys` só quando `collection[:mode_source_message_id] == message.id`, evitando o `bulk_incomplete` do `OutputValidator`.
- RF-04: `EMAIL_FIRST_REASONS = %w[assunto_orcamento negociacao duvida_proposta]` mais `negotiation_requested?`. Detectar "já enviado" por `LIKE` com prefixo do texto `before_qualified` nas mensagens de saída da conversa. Para a resposta que promete contato recusado, trocar por `commercial.human_request.first` quando o motivo for `pedido_humano`, senão pelo fallback. Estender `PRICE_PATTERN` com `\d\s?%\s(de\s)?desconto|desconto\sde\s\d`.
- RF-05/RF-06: novo argumento `human_request_repeated:` em `EscalationGate.decide`, ainda puro: `:approved` antes de `qualificado`. O cálculo fica em `EscalationService`, lendo as auditorias `commercial.escalation_refused` com `reason = pedido_humano` e `refusal = etapa_nao_qualificada`, e ignorando as mensagens que são pergunta de identidade. `Commercial::Rules.identity_question?` usa texto transliterado, um padrão de identidade e um padrão de pedido de pessoa que o anula. Textos novos: `scan_solo.commercial.human_request.{first,approved}`.
- RF-07: helper `unrepeated_text(key, repeat_key, **)` comparando com a última mensagem pública de saída. Chaves `*_repeat` em `en.yml`.
- RF-08: `ScanSolo::ConversationListener::TEMPLATE_ORIGINS` não inclui `ai`, e a guarda de `reconcile_delivery` nunca chama o `DeliveryReconciler` para resposta da IA (defeito também presente no patch de referência). Incluir `ai` no caminho do listener sem alterar as origens de template. `DeliveryReconciler#record_ai_reply_failure` sob `opportunity.with_lock`, com nota via `Messages::MessageBuilder` (`private: true`) e i18n `scan_solo.delivery.ai_reply_failed`. Em `PeriodSummary`, `messages.status IS DISTINCT FROM 3` no SQL de resposta e um `UNDELIVERED_SQL` com `BOOL_AND(status = 3)`.
- RF-09: `ensure_recipient_allowed!` privado em `EmailThread.post!`, lendo `AiAgentConfig.published_for(account).quote_recipient_email`. Para a exceção, buscar `ProposalVersion` por `scansolo_proposal_version_id`. Exceção `CustomExceptions::ScanSolo::RecipientNotAllowed`. Em `ReplyProcessor#post_correction!`, usar `Quote::Mailbox.resolve!(account).recipient`.
- RF-10: incluir a regra de ordem em `PromptBuilder::CONTINUITY_RULES` (sempre emitidas), sem ser a última (a última continua a de `nao_informado`), e as regras de "não repetir a explicação de valores", "1º pedido de pessoa" e "pergunta sobre IA não é escalate_to_commercial" em `PromptBuilder::ESCALATION_RULES`.
- RF-11/UI: textos em `app/javascript/dashboard/i18n/locale/en/scansolo.json` (inclusive `HANDLED_MANUALLY.BULK.TITLE/EMPTY`). No backend, filtrar `aguardando_artur` na consulta de `ReportBuilder#stalled`. A KPI `undelivered` em `Reports.vue` usa `?.total ?? t('SCANSOLO.COMMON.NOT_AVAILABLE')`. Teste de regressão de integração cobrindo `qualificado` sem cadência → resposta do comercial → proposta `awaiting_approval`.
- RNF-08: fixtures sintéticas sob `spec/fixtures/scan_solo/` (local sugerido), 1 arquivo por conversa, com entrada do lead e saída gravada do modelo por turno.
- Notas para o PLAN (não são requisitos): (1) RF-04 cita "prazo", mas não há motivo de prazo dedicado; conferir se `assunto_orcamento` cobre prazo. (2) RF-05 conta o 1º pedido na oportunidade sem janela de tempo; um pedido antigo faz o próximo já encaminhar (intencional). (3) RF-09: os chamadores atuais de `EmailThread.post!` (request, update, reply_processor, approval_request, notifications/email_adapter) usam `Mailbox.resolve!(...).recipient`; só `delivery_service` usa o contato. Confirmar que `Mailbox#recipient` = `quote_recipient_email` publicado.
- Overlay: refazer `rg -n "FieldResolver|AttemptRunner|EmailThread|PeriodSummary|DeliveryReconciler|EscalationGate" enterprise` antes de editar.

## Acceptance Criteria Summary
| ID | Criterion | Testable? |
|----|-----------|-----------|
| RF-01 | 9 obrigatórios com `area` inferida → conclui, 1 pedido, "(a confirmar)" no e-mail, 0 complementares (crit. 1) | Sim |
| RF-02 | E-mail "para envio" `confirmado` → `email` preenchido e conclusão; `inferido` não preenche. `email` existente nunca sobrescrito (crit. 2) | Sim |
| RF-03 | Fallback nunca pergunta complementar. Sem obrigatório faltante, conclui no turno | Sim |
| RF-04 | No máximo 1 texto `before_qualified*` por conversa, só para preço/prazo/negociação. Desconto % barrado (crit. 5) | Sim (escopo do "texto de valores" em RNF-09) |
| RF-05 | "Falar com atendente" 2x → 1ª sem link, 2ª com 1 link e 1 `commercial.escalated` (crit. 4) | Sim |
| RF-06 | Pergunta sobre IA 2x → 2 respostas de especialista virtual, 0 textos de valores, 0 escalações (crit. 3) | Sim |
| RF-07 | 0 textos fixos idênticos em mensagens públicas de saída seguidas | Sim |
| RF-08 | Única resposta `failed` → fora de `responded`, dentro de `undelivered`. 1 nota + 1 auditoria idempotentes, via evento `message_updated`; sucesso → 0 notas e 0 auditorias (crit. 6) | Sim |
| RF-09 | Destino fora da regra → exceção, 0 mensagens, 1 auditoria sem e-mail (crit. 8) | Sim |
| RF-10 | Prompt com a ordem de 5 passos. 0 campos repetidos no replay sintético (crit. 9) | Sim |
| RF-11 | Escada de `qualificado` inalterada (crit. 7). 0 follow-ups, proposta gerada após resposta do comercial e `aguardando_artur` fora de "Parados"/`stalled` (crit. 10) | Sim |
| UI-01 | "Entregue ao comercial" em todas as telas do status | Sim |
| UI-02 | KPI "Leads com resposta não entregue" tolera snapshot sem a chave | Sim |
| UI-03 | Motivo/ação do relatório com novos rótulos | Sim |
| RNF-01 | 0 migrações | Sim |
| RNF-07 | `./scripts/ralph-test.sh` verde | Sim |
| RNF-08 | Replay sintético (6 a 8 conversas fictícias, saídas gravadas, na suíte): 0 loops, 0 campos repetidos, 100% com pedido | Sim |
| RNF-09 | "Texto de valores" = só `before_qualified*`, máx. 1 por conversa antes de `qualificado` | Sim |

## Distribution by Repo (if multi-repo)
| Repo | RFs | Contracts |
|------|-----|-----------|
| ss-aiagentsystem (backend `app/services/scan_solo`, `lib/custom_exceptions`, `config/locales/en.yml`) | RF-01..RF-11 | CT-01, CT-02, CT-03, CT-04 |
| ss-aiagentsystem (frontend `app/javascript/dashboard`) | RF-08, RF-11, UI-01..UI-03 | CT-01 (consumo) |
