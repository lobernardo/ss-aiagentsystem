# Respostas do desenvolvedor (28/12/2026)

- **Q-01 (RF-11/UI-03/CT-01):** B. Tirar `aguardando_artur` da lista "Parados" e do contador `stalled`; rótulo "Entregue ao comercial"; renomear também o título da lista em massa `HANDLED_MANUALLY.BULK.TITLE`. Atualizar o CT-01 sobre `stalled`.
- **Q-02 (RNF-09):** A. "Texto de valores" = só `email_first.before_qualified*`. `quote_pending` e `quote_sent` ficam fora do limite do critério 5.
- **Q-03 (RF-02):** A. Só `email_envio_proposta` `confirmado` preenche `email` (e espelha em `contact.email`). `inferido` não.
- **Q-04 (RNF-08 / critério 9):** fixtures **sintéticas**, não conversas reais. Criar de 6 a 8 conversas fictícias que reproduzam os padrões de falha do input: campo inferido, e-mail só para envio, "é uma IA?" repetido, pedido de atendente repetido, preço repetido, coleta em bloco, resposta parcial. Saídas do modelo gravadas, num spec determinístico que roda em `./scripts/ralph-test.sh`. Não usar nem pedir textos de conversas reais (repo público). O replay com conversas reais fica fora do repositório e fora desta entrega, como validação antes do deploy. Reescrever o critério 9 de acordo.
- **Observações não bloqueantes do analyze** (motivo de prazo sem motivo próprio no RF-04, contagem do RF-05 sem limite de tempo, chamadores de `EmailThread.post!` no RF-09): registrar como notas para o PLAN. Não viram requisito novo.
