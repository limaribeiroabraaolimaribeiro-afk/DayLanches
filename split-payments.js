/* Split checkout: keep amounts in integer cents; Worker controls availability. */
(function(){
  'use strict';
  const money = cents => (cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
  const labels = {pix:'Pix',card:'Cartão',cash:'Dinheiro',online:'Pix ou cartão online'};
  let attempt = null, busy = false, modal = null, previousFocus = null, previousOverflow = '', onlineAvailable = false;
  try { attempt = JSON.parse(sessionStorage.getItem('dl-split-attempt-v1') || 'null'); } catch (_) {}
  function persist(){ try { if(attempt) sessionStorage.setItem('dl-split-attempt-v1',JSON.stringify(attempt)); else sessionStorage.removeItem('dl-split-attempt-v1'); } catch(_){} }
  window.splitPaymentPending = () => !!attempt;
  function close(){if(busy)return;modal?.remove();modal=null;document.body.style.overflow=previousOverflow;previousFocus?.focus();previousFocus=null;}
  function makeField(label,element){const wrapper=document.createElement('label');wrapper.style.cssText='display:grid;gap:5px;font-weight:600;font-size:.86rem';wrapper.append(label,element);return wrapper;}
  function select(options){const e=document.createElement('select');e.className='form-input';for(const [value,label] of options){const o=document.createElement('option');o.value=value;o.textContent=label;e.append(o);}return e;}
  function button(label,fn,cls='btn-primary'){const b=document.createElement('button');b.type='button';b.className=cls;b.textContent=label;b.onclick=fn;return b;}
  function parseCents(value){const v=String(value).trim().replace(',','.');if(!/^\d{1,6}(?:\.\d{1,2})?$/.test(v))return NaN;const [whole,fraction='']=v.split('.');return Number(whole)*100+Number(fraction.padEnd(2,'0'));}
  async function getStatus(){const {data,error}=await getSb().rpc('split_public_state',{p_order:attempt.id,p_key:attempt.key});if(error)throw error;return data;}
  function orderData(plan,ids){
    const f=state.form;
    return {id:ids.id,checkout_key:ids.key,order_number:ids.number,order_source:'site',
      customer_name:f.name,customer_phone:f.phone||'',delivery_type:state.deliveryType,
      items:state.cart.map(i=>({id:i.id,name:i.name,qty:i.qty,unitPrice:i.basePrice||getItemUnitPrice(i),finalUnitPrice:getItemUnitPrice(i),options:i.options||[],addons:i.addons||[],total:getItemTotal(i)})),
      subtotal:getSubtotal(),delivery_fee:getDeliveryFee(),total:getTotal(),payment_method:'split',split_plan:plan,
      payment_status:'pagamento_na_entrega',status:'novo',notes:f.notes||'',whatsapp_opt_in:false,whatsapp_sent:false,
      location:state.geo.lat?{lat:state.geo.lat,lng:state.geo.lon,accuracy:state.geo.accuracy||null,mapsLink:state.geo.link,routeLink:state.geo.routeLink,address:state.geo.address||null}:null,
      customer_address_text:state.geo.address||null};
  }
  function finishManual(status){
    const info=attempt;
    const parts=status.parts||info.plan;
    const lines=parts.map(p=>labels[p.method]+': '+money(p.amount_cents)+' — '+(p.status==='confirmed'?'confirmado':'a receber'));
    const manualPix=info.plan.some(p=>p.method==='pix'&&p.channel!=='online')&&!info.plan.some(p=>p.channel==='online');
    const msg='Olá, fiz um pedido com pagamento dividido pelo site.\nPedido: '+info.number+'\n'+lines.join('\n')+'\nTotal: '+money(info.total)+(manualPix?'\nGostaria de combinar o Pix antecipado. Por favor, enviem as instruções de pagamento.':'');
    const link='https://wa.me/'+STORE_WHATSAPP+'?text='+encodeURIComponent(msg);
    modal.querySelector('.split-actions')?.remove();
    modal.querySelector('[data-split-body]').replaceChildren();
    const body=modal.querySelector('[data-split-body]'), p=document.createElement('p');p.textContent='Pedido '+info.number+' registrado. '+lines.join(' | ')+(manualPix?' O Pix ainda não foi pago. Combine com a loja pelo WhatsApp.':'');
    const a=document.createElement('a');a.className='btn-primary';a.href=link;a.target='_blank';a.rel='noopener';a.textContent=manualPix?'Combinar Pix pelo WhatsApp':'Enviar pedido pelo WhatsApp';
    body.append(p,a,button('Concluir',()=>{attempt=null;persist();close();state.payMethod='split';state.orderId=info.number.replace(/^DL-/,'');navigateTo('confirmation');},'btn-secondary'));
  }
  async function submit(plan,total){
    if(busy)return;
    busy=true;state.submittingOrder=true;
    const body=modal.querySelector('[data-split-body]');const controls=[...modal.querySelectorAll('[data-split-body] button,[data-split-body] input,[data-split-body] select,.split-actions button')];controls.forEach(e=>e.disabled=true);
    const error=modal.querySelector('[data-split-error]');if(error)error.textContent='Processando...';
    try{
      if(!attempt){
        if(plan.some(p=>p.channel==='online')&&!onlineAvailable)throw Error('Pagamento online parcial indisponível.');
        if(await blockIfStoreClosed())throw Error('A loja está fechada.');
        if(Math.round(Number(getTotal())*100)!==total||!validateCartFulfillment()||!validateFreightQuote())throw Error('O pedido mudou. Volte e confira o carrinho.');
        if(!crypto.randomUUID)throw Error('Navegador sem suporte seguro. Abra o site em outro navegador.');
        const id=crypto.randomUUID(),key=crypto.randomUUID(),number='DL-SP-'+id.slice(0,12).toUpperCase();
        attempt={id,key,number,plan,total,payload:orderData(plan,{id,key,number}),cartSnapshot:localStorage.getItem('daylanches_cart')};
        if(!plan.some(p=>p.channel==='online'))attempt.payload.notes=[attempt.payload.notes,'Solicitado Pix antecipado pelo WhatsApp; confirmar recebimento real na gestão. Restante em dinheiro.'].filter(Boolean).join('\n');
        persist();
      }
      let status=await getStatus();
      if(!status){try{await saveOrderToSupabase(attempt.payload);}catch(e){if(e?.code!=='23505')throw e;}status=await getStatus();}
      if(!status)throw Error('Não foi possível confirmar o registro. Tente novamente sem criar outro pedido.');
      if(status.status==='cancelado')throw Error('Este pedido foi cancelado. Fale com a loja.');
      const online=attempt.plan.find(p=>p.channel==='online');
      if(online && status.payment_status==='aguardando_pagamento'){
        const res=await fetch(WORKER_URL+'/split-payment/create',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({orderId:attempt.id,checkoutKey:attempt.key})});
        const result=await res.json();if(!res.ok||!result.checkoutUrl)throw Error(result.error||'Não foi possível iniciar o pagamento. Fale com a loja.');
        localStorage.setItem('lastOrderNumber',attempt.number);localStorage.setItem('lastOrderMethod','split');
        const checkoutUrl=new URL(result.checkoutUrl);
        if(checkoutUrl.protocol!=='https:'||!(checkoutUrl.hostname==='infinitepay.io'||checkoutUrl.hostname.endsWith('.infinitepay.io')))throw Error('Endereço de pagamento inválido.');
        window.location.assign(checkoutUrl.href);return;
      }
      finishManual(status);
    }catch(e){if(error)error.textContent=e?.message||'Falha ao registrar pedido. Tente novamente.';else showToast('Não foi possível registrar o pedido.');}
    finally{
      busy=false;state.submittingOrder=false;
      controls.forEach(e=>e.disabled=false);
      if(error?.isConnected && attempt){
        controls.forEach(e=>e.disabled=true);
        error.textContent+=' Volte e abra Dividir pagamento para retomar este pedido.';
      }else if(error?.isConnected){
        body.querySelector('input')?.dispatchEvent(new Event('input'));
      }
    }
  }
  window.openSplitPayment=async function(){
    if(busy||modal||state.submittingOrder)return;
    if(!attempt){
      if(state.pendingOrderNumber){showToast('Conclua o pagamento anterior antes de dividir.');return;}
      if(!validateCartFulfillment()||await blockIfStoreClosed()||!validateFreightQuote())return;
      if(state.deliveryType==='delivery'&&(!state.geo.lat||state.geo.deliveryOutOfRange||!isStoreLocationConfigured())){showToast('Confira a localização da entrega antes de continuar.');return;}
    }
    if(modal||busy)return;
    previousFocus=document.activeElement;
    previousOverflow=document.body.style.overflow;
    modal=document.createElement('section');modal.className='split-screen';modal.setAttribute('role','dialog');modal.setAttribute('aria-modal','true');modal.setAttribute('aria-labelledby','split-screen-title');
    const header=document.createElement('header');header.className='split-header';
    const back=button('',close,'split-back');back.setAttribute('aria-label','Voltar ao checkout');
    const backIcon=document.createElement('i');backIcon.className='fas fa-arrow-left';backIcon.setAttribute('aria-hidden','true');back.append(backIcon);
    const brand=document.createElement('div');brand.className='logo split-brand';brand.setAttribute('aria-label','DayLanches');
    const day=document.createElement('span');day.className='logo-day';day.textContent='Day';
    const lanches=document.createElement('span');lanches.className='logo-lanches';lanches.textContent='Lanches';
    const burger=document.createElement('i');burger.className='fas fa-burger logo-burger';burger.setAttribute('aria-hidden','true');brand.append(day,lanches,burger);
    const step=document.createElement('span');step.className='split-header-step';step.textContent='Pagamento';header.append(back,brand,step);
    const heading=document.createElement('h2');heading.id='split-screen-title';heading.className='split-page-title';heading.textContent='Dividir pagamento';
    const body=document.createElement('div');body.dataset.splitBody='';body.className='split-body';
    const error=document.createElement('p');error.dataset.splitError='';error.className='split-error';error.setAttribute('role','status');
    body.append(heading);modal.append(header,body);document.body.append(modal);document.body.style.overflow='hidden';back.focus();
    modal.addEventListener('keydown',e=>{
      if(e.key==='Escape'){e.preventDefault();close();}
      if(e.key==='Tab'){const items=[...modal.querySelectorAll('button:not(:disabled),input:not(:disabled),a[href]')].filter(el=>el.getClientRects().length);if(!items.length)return;const first=items[0],last=items.at(-1);if(e.shiftKey&&document.activeElement===first){e.preventDefault();last.focus();}else if(!e.shiftKey&&document.activeElement===last){e.preventDefault();first.focus();}}
    });
    if(attempt){
      const p=document.createElement('p');p.textContent='Continue o pedido '+attempt.number+' sem gerar uma nova cobrança.';
      body.append(p,error,button('Continuar pedido',()=>submit(attempt.plan,attempt.total)));return;
    }
    onlineAvailable=false;
    const total=Math.round(Number(getTotal())*100);
    function node(tag,cls,txt){const n=document.createElement(tag);if(cls)n.className=cls;if(txt!==undefined)n.textContent=txt;return n;}
    function icon(name){const n=node('i','fas '+name);n.setAttribute('aria-hidden','true');return n;}
    const promo=node('div','split-promo');
    const promoCopy=node('div','split-promo-copy');promoCopy.append(node('strong','','Seu pedido, do seu jeito.'),node('span','','Pague uma parte agora e o restante '+(state.deliveryType==='pickup'?'na retirada.':'na entrega.')));
    const promoMark=icon('fa-burger');promoMark.className='fas fa-burger split-promo-mark';promo.append(promoCopy,promoMark);
    const totalCard=node('div','split-total');const totalRow=node('div','split-total-row');totalRow.append(node('span','','Total do pedido'),node('strong','',money(total)));totalCard.append(totalRow);
    const track=node('div','split-progress');track.setAttribute('aria-hidden','true');
    const fill=node('div','split-progress-fill');track.append(fill);totalCard.append(track);
    const online=node('section','split-online');
    const onlineRow=node('div','split-online-heading');
    const amount=node('input','split-amount');amount.id='split-online-amount';amount.type='text';amount.inputMode='decimal';amount.autocomplete='off';amount.placeholder='0,00';amount.maxLength=9;amount.setAttribute('aria-describedby','split-error');
    const label=node('label','split-field-label','Pagamento online');label.htmlFor=amount.id;
    const onlineIcon=node('span','split-online-icon');onlineIcon.append(icon('fa-credit-card'));
    onlineRow.append(onlineIcon,label,node('span','split-method-caption','Pix ou cartão'));
    const amountWrap=node('div','split-amount-wrap');amountWrap.append(node('span','split-currency','R$'),amount);
    online.append(onlineRow,amountWrap);
    const channel=state.deliveryType==='pickup'?'pickup':'delivery';
    const cash=node('section','split-cash');
    const cashIcon=node('div','split-cash-icon');cashIcon.append(icon('fa-money-bill-wave'));
    const cashLabel=node('div','split-cash-label');cashLabel.append(node('strong','','Dinheiro'),node('span','split-method-caption',channel==='pickup'?'Na retirada':'Na entrega'));
    const remaining=node('strong','split-remaining',money(total));remaining.setAttribute('aria-live','polite');cash.append(cashIcon,cashLabel,remaining);
    const notice=node('p','split-notice','Verificando pagamento online…');notice.setAttribute('role','status');
    const footer=node('div','split-actions');
    const submitBtn=button('Pagar online',()=>{if(plan&&onlineAvailable)submit(plan,total);});submitBtn.dataset.splitSubmit='true';
    const submitLabel=node('span','','Pagar online');submitBtn.replaceChildren(submitLabel,icon('fa-arrow-right'));
    const manualBtn=button('Combinar Pix pelo WhatsApp',()=>{if(!plan||onlineAvailable)return;const manual=[{method:'pix',channel,amount_cents:plan[0].amount_cents},plan[1]];submit(manual,total);},'btn-secondary');
    manualBtn.hidden=true;submitBtn.disabled=true;
    const safe=node('div','split-secure');safe.append(icon('fa-shield-halved'),node('span','','Pagamento seguro via InfinitePay'));
    footer.append(notice,submitBtn,manualBtn,safe);
    let plan=null;
    error.id='split-error';
    function update(){
      const cents=parseCents(amount.value),valid=Number.isSafeInteger(cents)&&cents>=200&&cents<total;
      const display=valid?cents:0;
      remaining.textContent=money(total-display);
      fill.style.width=(total>0?display/total*100:0)+'%';
      plan=valid?[{method:'online',channel:'online',amount_cents:cents},{method:'cash',channel,amount_cents:total-cents}]:null;
      submitLabel.textContent=valid?'Pagar '+money(cents)+' online':'Pagar online';
      submitBtn.disabled=!valid||!onlineAvailable;
      manualBtn.disabled=!valid||onlineAvailable;
      error.textContent=amount.value&&!valid?'Informe um valor de R$ 2,00 até '+money(Math.max(0,total-1))+'.':'';
      amount.setAttribute('aria-invalid',String(!!amount.value&&!valid));
    }
    amount.addEventListener('input',update);
    amount.addEventListener('blur',()=>{const cents=parseCents(amount.value);if(Number.isSafeInteger(cents)){amount.value=(cents/100).toFixed(2).replace('.',',');update();}});
    body.append(promo,totalCard,online,cash,error);modal.append(footer);update();
    const current=modal;
    try{const r=await fetch(WORKER_URL+'/split-payment/capabilities',{cache:'no-store'});onlineAvailable=r.ok&&(await r.json()).online===true;}catch(_){}
    if(modal!==current||attempt)return;
    notice.hidden=onlineAvailable;
    notice.textContent=onlineAvailable?'':'Pagamento online indisponível. Combine o Pix com a loja.';
    safe.hidden=!onlineAvailable;
    manualBtn.hidden=onlineAvailable;
    update();
  };
})();
