# Decisões do desenvolvedor sobre o PLAN (28/12/2026)

Decomposição confirmada (18 tasks, 5 fases).

- **OQ-01:** "é uma IA?" nunca conta como pedido de humano, em **todas as etapas**, inclusive `qualificado` (default do plano).
- **OQ-02:** criar a variante `human_request.approved_repeat` (texto abaixo).
- **OQ-03:** redação aprovada pelo Leo. Usar **exatamente** estes textos (en.yml, chaves sob o namespace que o PLAN já define):
  - human_request.first: "Sou o especialista virtual da ScanSOLO e posso adiantar o seu pedido por aqui, para o comercial já receber tudo pronto. Se preferir falar com uma pessoa, é só me dizer."
  - human_request.approved: "Claro! Você pode falar direto com o Artur, do nosso comercial, pelo WhatsApp: %{link} ou pelo e-mail %{email}."
  - human_request.approved_repeat: "Aqui está de novo o contato do Artur, do nosso comercial. WhatsApp: %{link}. Se ele demorar a responder, escreva para %{email}."
  - email_first.quote_pending_repeat: "Seu pedido vai para o Artur, do nosso comercial, e a resposta chega por e-mail. Se quiser, escreva para %{email}."
  - fallback_reply.concluded_repeat: "Recebido, obrigado!"
  - fallback_reply.ask_repeat: "Para o orçamento, ainda falta: %{fields}. Pode ser aproximado; se não tiver, responda \"não sei\"."
  - fallback_reply.generic_repeat: "Não consegui entender bem. Pode me explicar de outro jeito o que você precisa?"
  - delivery.ai_reply_failed (nota interna): "A resposta da IA não foi entregue ao cliente: %{reason}. Ele não recebeu a última mensagem."
- Os textos fixos que já existem **não mudam**.
- Se faltar algum texto novo além destes, usar o do protótipo e **listá-lo no PLAN para revisão**.
- **Link clicável:** o link precisa continuar clicável quando vem seguido de ponto final (ex.: `WhatsApp: %{link}.` em approved_repeat). Se houver risco de o ponto entrar no link, tirar o ponto. Incluir isso como critério de aceite e teste na task de textos.
