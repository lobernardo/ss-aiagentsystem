# Revisão 2 do desenvolvedor (28/12/2026) — sem código, sem commit

1. **`human_request.approved_repeat`, redação aprovada (substitui a anterior e encerra R-01):**
   "Se ele demorar a responder, escreva para %{email}. Aqui está de novo o WhatsApp do Artur, do nosso comercial: %{link}"
   O link fica no fim, sem pontuação depois. Ajustar T05, os testes de link clicável (o link é o último trecho da mensagem, ou vem seguido de espaço), o caso do 3º pedido em T08 e T15, e marcar R-01 como resolvido.

2. **RF-08, defeito na fiação (também está no patch de referência):** `ScanSolo::ConversationListener::TEMPLATE_ORIGINS` (`app/services/scan_solo/conversation_listener.rb:38`) não inclui a origem `ai`. A guarda da linha 57 faz `reconcile_delivery` nunca chamar o `DeliveryReconciler` para resposta da IA, então a nota privada não sairia em produção.
   - Incluir a mudança no listener (a origem `ai` passa a chegar ao `DeliveryReconciler`) sem alterar o comportamento das origens de template existentes.
   - Incluir um teste que passe pelo evento `message_updated` (listener → reconciler), não só pela chamada direta ao `DeliveryReconciler`.
   - Resposta da IA com status de sucesso (sent/delivered/read) não gera nota nem auditoria.
   - SPEC: deixar isso explícito no RF-08 e nos critérios de aceite (o caminho é o evento `message_updated`; sucesso → 0 notas e 0 auditorias).

3. **Premissas confirmadas (tirar [UNVERIFIED]):**
   - A5: `AuditEvent.subject` é polimórfico sem restrição de tipo, então `subject: Conversation` é aceito.
   - A6: no fluxo normal a oportunidade é criada pelo `OpportunityBootstrapService` antes do `AiTurnJob`. Reavaliar se T10 ainda precisa tratar resposta `ai` sem oportunidade; se não for alcançável no fluxo normal, simplificar (regra do CLAUDE.md: sem guardas especulativas).

4. **OQ-04, OQ-05, OQ-06:** fechar com a resposta padrão do PLAN.
