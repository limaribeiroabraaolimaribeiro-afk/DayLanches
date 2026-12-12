# Pagamento dividido — implantação controlada

Esta alteração é isolada da produção até a verificação dos testes. O sistema deve aceitar dois meios distintos, armazenar os valores em centavos e separar recebimento do cliente e repasse do dinheiro físico. Pix/cartão/dinheiro podem ser combinados presencialmente. Online + dinheiro permite Pix ou cartão no link; cartão online + Pix presencial utiliza link restrito a cartão. A InfinitePay mantém cartão habilitado em links, portanto não se oferece Pix exclusivo online quando a segunda parcela também é cartão.

## Pré-requisitos
- CI verde com PostgreSQL descartável e JavaScript.
- Testar a interface em celular e a versão atual do agente de impressão.
- Configurar a credencial Checkout InfinitePay como secret **INFINITEPAY_CHECKOUT_API_KEY** no Worker existente. Não colar a chave em código ou chat.
- Conferir o Worker implantado com o repositório e as duas rotas de webhook; não substituir configurações ou secrets.
- Executar uma compra controlada com aprovação real e testar o retorno, duplicidade, saldo do cliente e o repasse.
- Validar os fluxos de cliente, funcionário e gestor no ambiente de homologação.

## Ordem de implantação
1. Aplicar migração SQL após testes e backup. Não apagar pedidos, recebimentos ou histórico.
2. Implantar Worker mantendo bindings, secrets e configurações existentes.
3. Publicar frontend e gestão juntos e atualizar o agente de impressão.
4. Testar compra comum (regressão), as três combinações manuais e pagamento online parcial com repasse.
5. Confirmar financeiro: R$ 50 online + R$ 35 em dinheiro com entregador. O cliente fica quitado após a confirmação das duas partes, mas o caixa físico só recebe os R$ 35 após o repasse real.

## Limitações nesta branch
- A parte online está desabilitada quando a credencial Checkout está ausente.
- O repasse é confirmado por funcionário autorizado na gestão. Não há um portal autônomo de motoboy nesta implementação.
- Estorno e mudança do total de um pedido dividido ficam bloqueados até existir fluxo de conciliação individual. Cancelamento sem recebimento e sem link emitido é permitido.
- Não alterar registros históricos por inferência. O caso relatado deve ser conciliado com os comprovantes reais.
- Se o provedor retornar erro após a criação da cobrança, a tentativa fica travada para revisão, em vez de arriscar um segundo link.

A suíte de testes usa dados sintéticos e não cria cobranças reais. Não publicar apenas porque o código está no GitHub.
