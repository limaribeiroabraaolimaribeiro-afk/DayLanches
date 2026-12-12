/* Split checkout; no online charge unless the Worker reports single-use support. */
(function(){
  'use strict';
  const money = cents => (cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
  const labels = {pix:'Pix',card:'Cartão',cash:'Dinheiro',online:'Pix ou cartão online'};
  let attempt = null, busy = false, modal = null;
  try { attempt = JSON.parse(sessionStorage.getItem('dl-split-attempt-v1') || 'null'); } catch (_) {}
  function persist(){ try { if(attempt) sessionStorage.setItem('dl-split-attempt-v1',JSON.stringify(attempt)); else sessionStorage.removeItem('dl-split-attempt-v1'); } catch(_){} }
  window.splitPaymentPending = () => !!attempt;
  function close(){if(busy)return;modal?.remove();modal=null;document.body.style.overflow='';}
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
    const lines=(status.parts||info.plan).map(p=>labels[p.method]+': '+money(p.amount_cents)+' — '+(p.status==='confirmed'?'confirmado':'a receber'));
    const msg='Olá, fiz um pedido com pagamento dividido pelo site.\nPedido: '+info.number+'\n'+lines.join('\n')+'\nTotal: '+money(info.total);
    const link='https://wa.me/'+STORE_WHATSAPP+'?text='+encodeURIComponent(msg);
    modal.querySelector('[data-split-body]').replaceChildren();
    const body=modal.querySelector('[data-split-body]'), p=document.createElement('p');p.textContent='Pedido '+info.number+' registrado. '+lines.join(' | ');
    const a=document.createElement('a');a.className='btn-primary';a.href=link;a.target='_blank';a.rel='noopener';a.textContent='Enviar pedido pelo WhatsApp';
    body.append(p,a,button('Concluir',()=>{attempt=null;persist();close();state.payMethod='split';state.orderId=info.number.replace(/^DL-/,'');navigateTo('confirmation');},'btn-secondary'));
  }
  async function submit(plan,total){
    if(busy)return;
    busy=true;state.submittingOrder=true;
    const body=modal.querySelector('[data-split-body]');const controls=[...body.querySelectorAll('button,input,select')];controls.forEach(e=>e.disabled=true);
    const error=body.querySelector('[data-split-error]');if(error)error.textContent='Processando...';
    try{
      if(!attempt){
        if(!crypto.randomUUID)throw Error('Navegador sem suporte seguro. Abra o site em outro navegador.');
        const id=crypto.randomUUID(),key=crypto.randomUUID(),number='DL-SP-'+id.slice(0,12).toUpperCase();
        attempt={id,key,number,plan,total,payload:orderData(plan,{id,key,number})};persist();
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
        window.location.assign(result.checkoutUrl);return;
      }
      finishManual(status);
    }catch(e){if(error)error.textContent=e?.message||'Falha ao registrar pedido. Tente novamente.';else showToast('Não foi possível registrar o pedido.');}
    finally{busy=false;state.submittingOrder=false;controls.forEach(e=>e.disabled=false);}
  }
  window.openSplitPayment=async function(){
    if(busy||modal||state.submittingOrder)return;
    if(!attempt){
      if(state.pendingOrderNumber){showToast('Conclua o pagamento anterior antes de dividir.');return;}
      if(!validateCartFulfillment()||await blockIfStoreClosed()||!validateFreightQuote())return;
      if(state.deliveryType==='delivery'&&(!state.geo.lat||state.geo.deliveryOutOfRange||!isStoreLocationConfigured())){showToast('Confira a localização da entrega antes de continuar.');return;}
    }
    if(modal||busy)return;
    modal=document.createElement('div');modal.className='troco-overlay';modal.style.cssText='display:flex;z-index:2000';
    const panel=document.createElement('div');panel.className='troco-box';panel.style.cssText='max-height:90vh;overflow:auto;text-align:left;width:min(420px,95vw)';
    const heading=document.createElement('h3');heading.className='troco-title';heading.textContent='Dividir pagamento';
    const body=document.createElement('div');body.dataset.splitBody='';body.style.cssText='display:grid;gap:12px';
    const error=document.createElement('p');error.dataset.splitError='';error.setAttribute('role','status');error.style.color='#b45309';
    panel.append(heading,body,button('Voltar',close,'btn-secondary'));modal.append(panel);document.body.append(modal);document.body.style.overflow='hidden';
    if(attempt){const p=document.createElement('p');p.textContent='Continue o pedido '+attempt.number+' sem gerar uma nova cobrança.';body.append(p,error,button('Continuar pedido',()=>submit(attempt.plan,attempt.total)));return;}
    const total=Math.round(Number(getTotal())*100);const totalEl=document.createElement('strong');totalEl.textContent='Total: '+money(total);
    const mode=select([['local','Pagar as duas partes na entrega ou retirada']]);const first=select([['pix','Pix'],['card','Cartão'],['cash','Dinheiro']]);const second=select([['cash','Dinheiro'],['pix','Pix'],['card','Cartão']]);
    const amount=document.createElement('input');amount.className='form-input';amount.inputMode='decimal';amount.placeholder='Ex.: 50,00';
    const remaining=document.createElement('strong');let plan=null;
    const submitBtn=button('Confirmar divisão',()=>{if(plan)submit(plan,total);});
    function update(){
      const cents=parseCents(amount.value),rest=total-cents;remaining.textContent='Segunda parcela: '+money(Math.max(0,Number.isFinite(rest)?rest:0));
      const online=mode.value==='online',channel=state.deliveryType==='pickup'?'pickup':'delivery';
      const a=first.value,b=second.value;
      const valid=Number.isSafeInteger(cents)&&cents>0&&rest>0&&a!==b&&(!online||cents>=200);
      plan=valid?[{method:a,channel:online?'online':channel,amount_cents:cents},{method:b,channel,amount_cents:rest}]:null;
      submitBtn.disabled=!plan;error.textContent=valid?'':(amount.value?'Informe dois valores positivos e meios diferentes. Online: mínimo R$ 2,00.':'');
    }
    function configure(){
      first.replaceChildren();second.replaceChildren();
      const a=mode.value==='online'?[['online','Pix ou cartão online'],['card','Cartão online']]:[['pix','Pix'],['card','Cartão'],['cash','Dinheiro']];
      const b=mode.value==='online'?[['cash','Dinheiro']]:[['cash','Dinheiro'],['pix','Pix'],['card','Cartão']];
      for(const [v,l] of a)first.add(new Option(l,v));for(const [v,l] of b)second.add(new Option(l,v));update();
    }
    mode.onchange=configure;first.onchange=()=>{if(mode.value==='online'){second.replaceChildren(new Option('Dinheiro','cash'));if(first.value==='card')second.add(new Option('Pix','pix'));}update();};second.onchange=update;amount.oninput=update;
    body.append(totalEl,makeField('Quando pagar?',mode),makeField('Primeiro meio',first),makeField('Valor da primeira parte',amount),makeField('Segundo meio',second),remaining,error,submitBtn);update();
    try{const r=await fetch(WORKER_URL+'/split-payment/capabilities');if(r.ok&&(await r.json()).online===true)mode.add(new Option('Pagar a primeira parte online','online'));}catch(_){}
  };
})();