function esc(s) {
  return String(s || '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

function fmt(n) {
  return Number(n || 0).toFixed(2).replace('.', ',');
}

function buildReceiptHtml(order, paperType) {
  const w = paperType === 'A4' ? '210mm' : (paperType === '58mm' ? '54mm' : '74mm');
  const fs = paperType === '58mm' ? '10px' : (paperType === 'A4' ? '13px' : '12px');
  const pad = paperType === 'A4' ? 'max-width:210mm;margin:0 auto;padding:12mm;' : 'padding:2mm;';

  const num = order.order_number || (order.id ? order.id.slice(-8).toUpperCase() : '---');
  const dateTime = order.created_at ? new Date(order.created_at).toLocaleString('pt-BR') : '---';
  const items = Array.isArray(order.items) ? order.items : [];
  const isBalcao = order.delivery_type ? order.delivery_type === 'balcao' : order.order_source === 'balcao';
  const isDelivery = order.delivery_type === 'delivery';
  const hasMesa = isBalcao && order.table_number;
  const typeLabel = isDelivery ? 'DELIVERY' : (isBalcao ? 'BALCÃO' : (order.delivery_type === 'pickup' ? 'RETIRADA' : 'ENTREGA'));
  const payLabels = { pix:'PIX',pix_online:'PIX',card:'Cartão',card_online:'Cartão',cash:'Dinheiro',online:'Online',dinheiro:'Dinheiro',pix_loja:'Pix na loja',cartao_maquininha:'Cartão maquininha',a_definir:'A definir' };
  const parts = order.payment_method==='split' && Array.isArray(order.split_summary) ? order.split_summary : [];
  const splitLabels = {pix:'Pix',card:'Cartão',cash:'Dinheiro',online:'Online'};
  const payLabel = order.payment_method==='split' ? (parts.length ? parts.map(p=>(splitLabels[p.method]||'Pagamento')+' R$ '+(Number(p.amount_cents)/100).toFixed(2).replace('.',',')+' ('+(p.status==='confirmed'?'recebido':'a receber')+')').join(' + ') : 'Dividido — consultar gestão') : (payLabels[order.payment_method] || order.payment_method || '---');
  /* payment_method 'a_definir' (ou vazio) nunca aparece na comanda impressa —
     é só o estado interno de "mesa ainda não fechou a conta". */
  const showPayMethod = !!order.payment_method && order.payment_method !== 'a_definir';
  const fee = Number(order.delivery_fee || 0);
  const addressText = order.customer_address_text || (order.location?.address) || '';
  const loc = order.location && typeof order.location === 'object' ? order.location : null;

  const itemsHtml = items.map(i => {
    const t = i.total || (i.finalUnitPrice||i.unitPrice||0)*(i.qty||1) || 0;
    const opts = (i.options||[]).map(og => `<div class="rc-opt">· ${esc(og.groupTitle)}: ${(og.items||[]).map(oi=>esc(oi.name)).join(', ')}</div>`).join('');
    const note = i.notes ? `<div class="rc-opt">Obs: ${esc(i.notes)}</div>` : '';
    return `<div class="rc-item"><span>${i.qty||1}x ${esc(i.name)}</span><span>R$ ${fmt(t)}</span></div>${opts}${note}`;
  }).join('') || '<div>---</div>';

  return `<!DOCTYPE html>
<html lang="pt-BR">
<head><meta charset="UTF-8">
<style>
  @page { size: ${paperType === 'A4' ? 'A4' : (paperType === '58mm' ? '58mm' : '80mm')} auto; margin: 2mm; }
  *{box-sizing:border-box;margin:0;padding:0}
  body{font-family:Arial,Helvetica,sans-serif;font-size:${fs};color:#000;background:#fff;width:${w};${pad}line-height:1.4}
  .rc-hd{text-align:center;border-bottom:2px solid #000;padding-bottom:4px;margin-bottom:4px}
  .rc-brand{font-size:16px;font-weight:900;text-transform:uppercase;letter-spacing:.06em}
  .rc-sub{font-size:9px;font-weight:700;text-transform:uppercase;letter-spacing:.15em}
  .rc-sep{border:none;border-top:1px dashed #000;margin:4px 0}
  .rc-row{display:flex;justify-content:space-between;gap:4px;font-size:11px}
  .rc-lbl{font-size:9px;font-weight:700;text-transform:uppercase;color:#555;letter-spacing:.04em}
  .rc-val{font-weight:700}
  .rc-type{text-align:center;font-size:13px;font-weight:900;text-transform:uppercase;letter-spacing:.1em;padding:3px 0;border:2px solid #000;margin:4px 0}
  .rc-status{text-align:center;font-size:11px;font-weight:900;text-transform:uppercase;padding:3px 0;border:1px solid #000;margin:3px 0}
  .rc-item{display:flex;justify-content:space-between;padding:2px 0;font-weight:700;font-size:12px}
  .rc-item+.rc-item{border-top:1px dotted #ccc}
  .rc-opt{margin-left:10px;font-size:10px;color:#333;font-weight:400}
  .rc-total{display:flex;justify-content:space-between;font-size:14px;font-weight:900;padding:4px 0}
  .rc-ft{text-align:center;font-size:9px;font-weight:700;text-transform:uppercase;letter-spacing:.03em;color:#555;margin-top:4px}
</style>
</head>
<body>
  <div class="rc-hd"><div class="rc-brand">Day Lanches</div><div class="rc-sub">Comanda do pedido</div></div>
  <div class="rc-row"><span>Pedido: <strong>#${esc(num)}</strong></span><span>${dateTime}</span></div>
  <hr class="rc-sep">
  <div class="rc-type">${typeLabel}${hasMesa ? ' — MESA ' + order.table_number : ''}</div>
  <hr class="rc-sep">
  <div><span class="rc-lbl">Cliente</span><br><span class="rc-val">${esc(order.customer_name||'---')}</span></div>
  ${isDelivery ? `
  ${order.customer_phone ? `<div><span class="rc-lbl">Telefone</span><br><span class="rc-val">${esc(order.customer_phone)}</span></div>` : ''}
  ${addressText ? `<div style="margin-top:2px"><span class="rc-lbl">Endereço</span><br><span class="rc-val" style="font-size:10px;white-space:pre-line">${esc(addressText)}</span></div>` : ''}
  ${loc?.neighborhood ? `<div><span class="rc-lbl">Bairro</span><br><span class="rc-val">${esc(loc.neighborhood)}</span></div>` : ''}
  ${loc?.complement ? `<div><span class="rc-lbl">Complemento</span><br><span class="rc-val">${esc(loc.complement)}</span></div>` : ''}
  ${loc?.reference ? `<div><span class="rc-lbl">Referência</span><br><span class="rc-val">${esc(loc.reference)}</span></div>` : ''}
  ${fee > 0 ? `<div><span class="rc-lbl">Taxa de entrega</span><br><span class="rc-val">R$ ${fmt(fee)}</span></div>` : ''}
  <hr class="rc-sep">
  ${showPayMethod ? `<div class="rc-status">FORMA DE PAGAMENTO: ${esc(payLabel.toUpperCase())}</div>` : ''}
  ${order.notes ? `<div style="margin-top:3px"><span class="rc-lbl">Observação</span><br><span style="font-size:11px">${esc(order.notes)}</span></div>` : ''}
  <hr class="rc-sep">
  <div class="rc-lbl">Itens</div>
  ${itemsHtml}
  <hr class="rc-sep">
  <div class="rc-row" style="font-size:11px"><span>Subtotal</span><span>R$ ${fmt(order.subtotal||0)}</span></div>
  ${fee > 0 ? `<div class="rc-row" style="font-size:11px"><span>Taxa de entrega</span><span>R$ ${fmt(fee)}</span></div>` : ''}
  <div class="rc-total"><span>TOTAL</span><span>R$ ${fmt(order.total||0)}</span></div>
  ` : `
  ${(!isBalcao && order.customer_phone) ? `<div><span class="rc-lbl">Telefone</span><br><span class="rc-val">${esc(order.customer_phone)}</span></div>` : ''}
  ${(!isBalcao && addressText) ? `<div style="margin-top:2px"><span class="rc-lbl">Endereço</span><br><span class="rc-val" style="font-size:10px">${esc(addressText)}</span></div>` : ''}
  <hr class="rc-sep">
  ${showPayMethod ? `<div class="rc-status">FORMA DE PAGAMENTO: ${esc(payLabel.toUpperCase())}</div>` : ''}
  <hr class="rc-sep">
  <div class="rc-lbl">Itens</div>
  ${itemsHtml}
  ${order.notes ? `<div style="margin-top:3px"><span class="rc-lbl">Obs</span><br><span style="font-size:11px">${esc(order.notes)}</span></div>` : ''}
  <hr class="rc-sep">
  <div class="rc-row" style="font-size:11px"><span>Subtotal</span><span>R$ ${fmt(order.subtotal||0)}</span></div>
  ${fee > 0 ? `<div class="rc-row" style="font-size:11px"><span>Entrega</span><span>R$ ${fmt(fee)}</span></div>` : ''}
  <div class="rc-total"><span>TOTAL</span><span>R$ ${fmt(order.total||0)}</span></div>
  `}
  <hr class="rc-sep">
  <div class="rc-ft">Day Lanches — sabor que marca</div>
</body>
</html>`;
}

/* Aviso curto de itens adicionados depois à comanda de uma mesa já impressa
   (Balcão). `order.items` aqui já vem só com os itens novos (o Worker faz o
   corte) — não repete os itens antigos, então a cozinha não vê duplicidade.
   Sem preços/total/pagamento: é aviso de produção, não recibo. */
function buildAdditionReceiptHtml(order, paperType) {
  const w = paperType === 'A4' ? '210mm' : (paperType === '58mm' ? '54mm' : '74mm');
  const fs = paperType === '58mm' ? '10px' : (paperType === 'A4' ? '13px' : '12px');
  const pad = paperType === 'A4' ? 'max-width:210mm;margin:0 auto;padding:12mm;' : 'padding:2mm;';

  const num = order.order_number || (order.id ? order.id.slice(-8).toUpperCase() : '---');
  const dateTime = new Date().toLocaleString('pt-BR');
  const items = Array.isArray(order.items) ? order.items : [];
  const hasMesa = !!order.table_number;

  const itemsHtml = items.map(i => {
    const opts = (i.options||[]).map(og => `<div class="rc-opt">· ${esc(og.groupTitle)}: ${(og.items||[]).map(oi=>esc(oi.name)).join(', ')}</div>`).join('');
    const note = i.notes ? `<div class="rc-opt">Obs: ${esc(i.notes)}</div>` : '';
    return `<div class="rc-item"><span>${i.qty||1}x ${esc(i.name)}</span></div>${opts}${note}`;
  }).join('') || '<div>---</div>';

  return `<!DOCTYPE html>
<html lang="pt-BR">
<head><meta charset="UTF-8">
<style>
  @page { size: ${paperType === 'A4' ? 'A4' : (paperType === '58mm' ? '58mm' : '80mm')} auto; margin: 2mm; }
  *{box-sizing:border-box;margin:0;padding:0}
  body{font-family:Arial,Helvetica,sans-serif;font-size:${fs};color:#000;background:#fff;width:${w};${pad}line-height:1.4}
  .rc-hd{text-align:center;border-bottom:2px solid #000;padding-bottom:4px;margin-bottom:4px}
  .rc-brand{font-size:16px;font-weight:900;text-transform:uppercase;letter-spacing:.06em}
  .rc-sub{font-size:9px;font-weight:700;text-transform:uppercase;letter-spacing:.15em}
  .rc-sep{border:none;border-top:1px dashed #000;margin:4px 0}
  .rc-row{display:flex;justify-content:space-between;gap:4px;font-size:11px}
  .rc-lbl{font-size:9px;font-weight:700;text-transform:uppercase;color:#555;letter-spacing:.04em}
  .rc-val{font-weight:700}
  .rc-type{text-align:center;font-size:15px;font-weight:900;text-transform:uppercase;letter-spacing:.1em;padding:4px 0;border:2px solid #000;margin:4px 0}
  .rc-item{display:flex;justify-content:space-between;padding:3px 0;font-weight:700;font-size:13px}
  .rc-item+.rc-item{border-top:1px dotted #ccc}
  .rc-opt{margin-left:10px;font-size:10px;color:#333;font-weight:400}
  .rc-ft{text-align:center;font-size:9px;font-weight:700;text-transform:uppercase;letter-spacing:.03em;color:#555;margin-top:4px}
</style>
</head>
<body>
  <div class="rc-hd"><div class="rc-brand">Day Lanches</div><div class="rc-sub">Item adicionado</div></div>
  <div class="rc-row"><span>Pedido: <strong>#${esc(num)}</strong></span><span>${dateTime}</span></div>
  <hr class="rc-sep">
  <div class="rc-type">ADICIONAL${hasMesa ? ' — MESA ' + order.table_number : ''}</div>
  <hr class="rc-sep">
  <div><span class="rc-lbl">Cliente</span><br><span class="rc-val">${esc(order.customer_name||'---')}</span></div>
  <hr class="rc-sep">
  <div class="rc-lbl">Itens novos</div>
  ${itemsHtml}
  <hr class="rc-sep">
  <div class="rc-ft">Day Lanches — sabor que marca</div>
</body>
</html>`;
}

function buildTestReceiptHtml(paperType) {
  const width = paperType === 'A4' ? '210mm' : (paperType === '58mm' ? '58mm' : '80mm');
  const fontSize = paperType === '58mm' ? '11px' : (paperType === 'A4' ? '14px' : '13px');
  const now = new Date().toLocaleString('pt-BR');

  return `<!DOCTYPE html>
<html lang="pt-BR">
<head>
<meta charset="UTF-8">
<style>
  * { box-sizing: border-box; margin: 0; padding: 0; }
  body {
    font-family: 'Segoe UI', Arial, sans-serif;
    font-size: ${fontSize};
    color: #000;
    background: #fff;
    width: ${width};
    ${paperType === 'A4' ? 'max-width: 210mm; margin: 0 auto; padding: 15mm;' : 'padding: 4mm;'}
    text-align: center;
  }
  .brand { font-size: 1.8em; font-weight: 900; text-transform: uppercase; margin-bottom: 10px; }
  .title { font-size: 1.1em; font-weight: 700; margin-bottom: 10px; }
  .date { font-size: .85em; color: #444; margin-bottom: 14px; }
  .ok { font-size: 1em; font-weight: 700; border-top: 1px dashed #000; padding-top: 10px; }
</style>
</head>
<body>
  <div class="brand">DAY LANCHES</div>
  <div class="title">Teste de impressão</div>
  <div class="date">${now}</div>
  <div class="ok">Impressora configurada com sucesso</div>
</body>
</html>`;
}

window.buildReceiptHtml = buildReceiptHtml;
window.buildAdditionReceiptHtml = buildAdditionReceiptHtml;
window.buildTestReceiptHtml = buildTestReceiptHtml;
