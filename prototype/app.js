const $=s=>document.querySelector(s), app=$('#app'), sheet=$('#sheet');
const esc=v=>String(v??'').replace(/[&<>"']/g,k=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[k]));
const ico=(n,w=18)=>`<svg width="${w}" height="${w}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${glyphs[n]||glyphs.Package}</svg>`;
const btn=(a,content,cls='',label='')=>`<button type="button" class="${cls}" data-do="${a}" ${label?`aria-label="${esc(label)}" title="${esc(label)}"`:''}>${content}</button>`;
const get=id=>items.find(i=>i.id===Number(id));
const cat=c=>categories[c];
const count=c=>items.filter(i=>i.c===c).length;
const pending=()=>[...items,...outfits].filter(i=>i.pending);
const label=(i)=>i.pending?`<span class="warning">${ico('CloudOff',14)}待同步</span>`:'';
const tagsOf=i=>i.tags.split(/[,，、\s]+/).filter(Boolean);
const expDays=i=>i.exp?Math.round((Date.parse(i.exp)-Date.parse(day()))/86400000):null;
const expiry=i=>{let n=expDays(i);return !i.qty?'已用完':n===null?'':n<0?'已过期':n===0?'今天到期':n===1?'明天到期':n<=7?n+' 天后到期':''};
const qty=i=>i.qty+' '+i.unit;
const room=i=>i.loc?i.loc.split(/\s*[/＞>]\s*/):['未设位置'];
const compact=i=>room(i).slice(0,2).map(esc).join(' · ');
const findText=i=>[i.name,i.sub,i.loc,i.tags,i.owner,i.extra,i.note,cat(i.c).name].join(' ').toLowerCase();
const logo=`<svg viewBox="0 0 36 36" width="33" height="33" aria-hidden="true"><path fill="#30594a" d="M2 15Q2 13 5 11L15 3Q18 1 21 3L32 12Q34 14 34 17V29Q34 34 29 34H7Q2 34 2 29Z"/><path fill="#f9f4e6" d="M9 17l9-4 9 4v10H9Z"/><path stroke="#30594a" stroke-width="1.8" fill="none" d="M8 17l10 4 10-4m-10 4v7"/><circle cx="28.5" cy="6" r="3.8" fill="#e6975d"/></svg>`;
let page='home',c=-1,sub='',query='',chosen=[],lookName='',loc='',history=[],preview=false;
let online=true,lastSync=Date.now(),timer,uploading=false,noticeTimer,model=null;
const time=stamp=>new Date(stamp).toLocaleTimeString('zh-CN',{hour12:false,hour:'2-digit',minute:'2-digit'});
function toast(t){
 $('#toast').classList.remove('show');
 let box=$('#toast');
 if(sheet.open){
  box=sheet.querySelector('.message')||document.createElement('div');
  box.className='message';box.setAttribute('role','status');sheet.append(box);
 }
 box.textContent=t; box.classList.add('show');
 clearTimeout(noticeTimer);noticeTimer=setTimeout(()=>box.classList.remove('show'),2800);
}
function modal(html,wide=false){
 sheet.className=wide?'large':'';sheet.innerHTML=html;
 if(!sheet.open)sheet.showModal();
 sheet.scrollTop=0;
}
const close=()=>sheet.close();
const xBtn=()=>btn('close',ico('X',19),'round close','关闭');
function status(){
 const n=pending().length;
 return `<span class="signal ${!online||n?'amber':''}"></span>${!online?'主机离线':uploading?'同步中':n?'主机在线':'已同步'}${n?' · '+n+' 待同步':''}`;
}
function navigation(){
 const nav=(action,icon,title,active,badge='')=>btn(action,`${ico(icon,19)}<span>${title}</span>${badge!==''?`<small>${badge}</small>`:''}`,'nav'+(active?' active':''));
 const primary=[['home','MessageCircle','问一问'],['all','LayoutGrid','全部物品'],['places','MapPin','存放位置'],['looks','Layers','我的搭配']];
 return `<aside>
 <div class="brand">${logo}家有</div>
 <nav>${primary.map(([a,ic,t])=>nav(a,ic,t,page===a&&c<0,a==='all'?items.length:'')).join('')}</nav>
 <div class="group">常用分类</div><nav>${categories.slice(0,6).map((v,j)=>nav('cat:'+j,v.icon,v.name,c===j&&page==='all',count(j))).join('')}${nav('categories','Shapes','全部分类',page==='categories')}</nav>
 <div class="bottom">${nav('settings','Settings','模型设置',false)}
 ${btn('sync',`${ico('Server',20)}<span>家庭主机<small class="state">${status()}</small></span>${ico('ChevronRight',15)}`,'server')}</div></aside>
 <div class="tabbar">${[...primary.slice(0,2),['add','Plus','新增'],primary[3],['more','Menu','更多']].map(([a,ic,t])=>btn(a,ico(ic,21)+t,(page===a?'current ':'')+(a==='add'?'emphasis':''))).join('')}</div>`;
}
function photo(i){
 if(i.image)return `<span class="pic"><img src="${esc(i.image)}" alt="${esc(i.name)}"></span>`;
 if(i.photo==null)return `<span class="pic empty-pic">${ico(cat(i.c).icon,40)}</span>`;
 return `<span class="pic"><span class="product" role="img" aria-label="${esc(i.name)}" style="background-position:${(i.photo%4)*100/3}% ${Math.floor(i.photo/4)*100/3}%"></span></span>`;
}
function tile(i,select=false){
 const on=select&&chosen.includes(i.id);
 return btn((select?'choose:':'item:')+i.id,`${photo(i)}${select?`<span class="check">${on?ico('Check',16):''}</span>`:''}
 <span class="name">${esc(i.name)}</span><span class="place">${!i.qty?'已用完':i.c===1||i.c===2?esc(qty(i))+' · ':''}${compact(i)}</span>
 ${i.pending?label(i):expiry(i)?`<em>${expiry(i)}</em>`:i.low!=null&&i.qty<=i.low?'<em>余量较少</em>':''}`,'tile'+(on?' picked':''));
}
function grid(list,extra='',select=false){
 return list.length?`<div class="grid ${extra}">${list.map(i=>tile(i,select)).join('')}</div>`:empty('这里还没有物品',btn('add',ico('Plus')+'新增物品','solid'));
}
const empty=(title,action='')=>`<div class="empty">${ico('PackageOpen',40)}<h3>${esc(title)}</h3>${action}</div>`;
function render(){
 const titles={home:'问一问',all:c<0?'全部物品':cat(c).name,places:loc||'存放位置',looks:'我的搭配',compose:'新建搭配',categories:'全部分类'};
 const title=titles[page], mobileTitle=page==='home'?'家有':title;
 const content={home:homePage,all:listPage,places:placePage,looks:looksPage,compose:composePage,categories:categoriesPage}[page]();
 app.innerHTML=`<div id="device" class="${preview?'preview':''}"><div class="shell">
 ${navigation()}<main><header><div class="crumb">${ico('House',16)}我的家 ${ico('ChevronRight',14)} <b>${esc(title)}</b></div>
 <div class="mini-brand">${logo}${esc(mobileTitle)}</div><div class="h-actions">
 ${btn('sync',`<span class="state">${status()}</span>`,'phone-sync')}
 ${btn('preview',ico('Smartphone',18),'round deviceToggle','预览 iPhone 布局')}
 ${btn('add',ico('Plus',18)+'新增物品','solid add')}</div></header>
 <div class="body ${page==='home'?'start':''}">${content}</div>
 </main></div></div>${preview?btn('preview',ico('Monitor',16)+'返回桌面布局','return'):''}`;
}
function go(p,category=-1){
 page=p;c=category;sub='';query='';loc='';close();render();window.scrollTo(0,0);
}
function homePage(){
 const suggestions=[['MapPin','我的围巾放哪了？'],['Clock3','哪些食物快到期了？'],['Package','抽纸还剩多少？']];
 return `<section class="chat ${history.length?'talking':''}">${!history.length?
 `${$('#illustration').innerHTML}<h1>想找家里的什么？</h1>`:`<div class="row"><h2>问一问</h2>${btn('clear',ico('Plus',16)+'新对话','link')}</div>
 ${history.map(({q,answer,ids})=>`<div class="bubble">${esc(q)}</div><div class="reply">${logo}<div><strong>${esc(answer)}</strong><div class="hint">本机记录 · ${!online?'主机离线，上次同步 '+time(lastSync):'本地查找'}${pending().length?' · 含待同步数据':''}</div></div></div>
 ${ids.length?grid(ids.map(get),'answers'):''}`).join('')}`}
 <form id="ask"><input name="question" autocomplete="off" aria-label="向家有提问" placeholder="问问家有，或输入物品、位置、标签…" maxlength="100" required>
 <div class="row"><div class="flex">${btn('photo',ico('Camera',20),'round','拍照或从订单截图新增')}${btn('settings',ico('Sparkles',15)+'本地查找'+ico('ChevronDown',13),'model')}</div>
 <button class="send" type="submit" aria-label="发送问题">${ico('ArrowUp',22)}</button></div></form>
 <div class="suggestions">${suggestions.map(([ic,t],j)=>btn('ask:'+j,ico(ic,15)+t,'chip')).join('')}</div></section>
 ${history.length?'':`<section class="recent"><div class="row"><h2>最近新增</h2>${btn('all','查看全部 '+ico('ArrowRight',16),'link')}</div>
 ${grid(items.slice(0,5),'latest')}</section>`}`;
}
function search(q){
 const s=q.trim().toLowerCase(),prev=history.at(-1)?.ids.map(get)||[];
 const normal=s.replace(/[？?。！\s]/g,'');
 const nth=normal.match(/第([一二三四五六七八九1-9])/);
 let result,answer;
 if(nth&&prev.length){
  const index=Number(nth[1])||' 一二三四五六七八九'.indexOf(nth[1]);result=prev.slice(index-1,index);
 }else if(/到期|过期|临期/.test(s)){
  const expired=/已过期|过期了/.test(s),fridge=s.includes('冰箱');
  const food=items.filter(i=>i.c===1&&i.qty&&(!fridge||i.loc.includes('冰箱')));
  result=food.filter(i=>i.exp&&(expired?expDays(i)<0:expDays(i)>=0&&expDays(i)<=7)).sort((a,b)=>a.exp.localeCompare(b.exp));
  const unknown=food.filter(i=>!i.exp).length;
  const [,m,d]=day(7).split('-');
  const range=expired?'已过期':'今天至 '+Number(m)+' 月 '+Number(d)+' 日到期';
  answer=(fridge?'冰箱里':'')+range+'的食物有 '+result.length+' 批。';
  if(result.length)answer+=result.map(i=>i.name+'（'+expiry(i)+'）').join('、')+'。';
  if(unknown)answer+='另有 '+unknown+' 批没填到期日。';
 }else{
  const base=/只看|其中|这些|里面的/.test(s)&&prev.length?prev:items;
  const fields=i=>[i.name,i.sub,cat(i.c).name,...tagsOf(i),...room(i),'牛奶','抽纸','纸巾','鸡蛋','衬衫','裤子','风衣','植物','耳机','毛衣','围巾','电热壶','面包','牛仔裤','帽子','衣服','鞋子','衣物','食物','食品','日用品','电器'].filter(v=>v.length>1);
  const alias={衣服:'衣橱',衣物:'衣橱',食品:'食品饮料',食物:'食品饮料',植物:'花草园艺',电器:'家用电器',日用品:'日用清洁',鞋子:'鞋靴'};
  const terms=[...new Set(items.flatMap(fields))].filter(v=>s.includes(v.toLowerCase())).map(v=>Object.hasOwn(alias,v)?alias[v]:v);
  if(/冬天|冬装/.test(s))terms.push('冬季');
  const wantMine=/我的|只看我/.test(s);
  const stripped=normal.replace(/我家|家里|现在|还有|哪些|什么|东西|物品|全部|所有|我的|只看|有没有|有|在哪儿|在哪|放哪了|多少|吗|的/g,'');
  result=base.filter(i=>(!wantMine||i.owner==='我')&&(terms.length?terms.every(t=>findText(i).includes(t.toLowerCase())):stripped?findText(i).includes(stripped):true));
 }
 if(!answer&&result.length===1){
  const i=result[0]; answer=i.name+(i.qty?'还有 '+qty(i):'已用完')+'，'+(i.loc?'放在'+i.loc:'还没记录位置')+'。'+(/买|购入/.test(s)?i.bought?'购买日期为 '+i.bought+'。':'没有填写购买日期。':'');
 }
 if(!answer)answer=result.length?`找到 ${result.length} 条相关记录，点开可以查看详情。`:'这台设备上没有找到匹配记录。试试物品名称、标签或房间。';
 history.push({q,answer,ids:result.map(i=>i.id)});render();$('#ask').scrollIntoView({block:'nearest'});
}

function categoriesPage(){
 return `<div class="row"><h1>全部分类</h1><span class="hint">${categories.length} 个分类</span></div><div class="catalog">${categories.map(({name,icon,sub},j)=>btn('cat:'+j,`<span class="swatch">${ico(icon,22)}</span><span><b>${name}</b><small>${sub.slice(0,3).join(' · ')}</small></span><span>${count(j)} ${ico('ChevronRight',14)}</span>`,'category')).join('')}</div>`;
}
function groupFilter(){
 if(c<0)return items.filter(i=>findText(i).includes(query.trim().toLowerCase()));
 return items.filter(i=>i.c===c&&(!sub||i.sub===sub)&&findText(i).includes(query.trim().toLowerCase()));
}
function listPage(){
 const options=c<0?categories.map(v=>v.name):cat(c).sub;
 return `<div class="row"><h1>${c<0?'全部物品':cat(c).name}<small id="tally">${groupFilter().length} 条</small></h1>
 ${c===0?btn('compose',ico('Layers')+'新建搭配','tint'):btn('categories',ico('LayoutGrid',16)+'全部分类','link')}</div>
 <div class="bar">${ico('Search',17)}<input autocomplete="off" id="filter" placeholder="按名称、标签、位置查找" aria-label="查找物品" value="${esc(query)}"></div>
 <div class="chips">${btn('filter:-1','全部','chip'+(!sub?' selected':''))}${options.map((s,j)=>btn((c<0?'cat:':'filter:')+j,s,'chip'+(s===sub?' selected':''))).join('')}</div>
 <div id="cards">${grid(groupFilter())}</div>`;
}
function placePage(){
 const rooms=[...new Set(items.map(i=>room(i)[0]))];
 const inRoom=items.filter(i=>room(i)[0]===loc);
 return loc?`<div class="row"><h1>${esc(loc)}</h1>${btn('places',ico('ArrowLeft',15)+'所有位置','link')}</div>
 ${[...new Set(inRoom.map(i=>i.loc))].map(l=>`<h3 class="path">${ico('MapPin',16)}${esc(l)||'未设位置'}</h3>${grid(inRoom.filter(i=>i.loc===l))}`).join('')}`:
 `<h1>存放位置</h1><div class="catalog">${rooms.map((name,j)=>{
  const batch=items.filter(i=>room(i)[0]===name);
  return btn('room:'+j,`${photo(batch[0])}<span><b>${esc(name)}</b><small>${batch.length} 条记录</small></span>${ico('ChevronRight',16)}`,'category');}).join('')}</div>`;
}
function looksPage(){
 return `<div class="row"><h1>我的搭配</h1>${btn('compose',ico('Plus',17)+'新建搭配','solid')}</div>${outfits.map(o=>`<section class="look"><h2>${esc(o.name)} <small>${o.ids.length} 件</small>${label(o)}</h2>${grid(o.ids.map(get),'look-grid')}</section>`).join('')}`;
}
function composePage(){
 return `<div class="row"><h1>新建搭配</h1>${btn('looks',ico('X')+'取消','link')}</div>
 <div class="selectedLook">${chosen.length?chosen.map(j=>btn('choose:'+j,photo(get(j))+ico('X',14),'remove','移除'+get(j).name)).join(''):'在衣橱里选两件或更多单品'}</div>
 <form id="saveLook"><input aria-label="搭配名称" name="lookName" id="lookName" required maxlength="30" placeholder="给这身搭配起个名字" value="${esc(lookName)}">
 <button type="submit" class="solid" ${chosen.length<2?'disabled':''}>保存搭配 · ${chosen.length}</button></form>
 ${grid(items.filter(i=>i.c===0),'',true)}`;
}
const pair=(k,v)=>`<div class="kv"><dt>${k}</dt><dd>${v||'未填写'}</dd></div>`;
function detail(id){
 const i=get(id);
 const clothing=i.c===0,stock=[1,2].includes(i.c);
 const extras=[
  pair('存放位置',esc(i.loc)),pair('购买日期',i.bought||'未知'),pair('归属',esc(i.owner)),
  pair('标签',tagsOf(i).map(t=>`<span class="tag">${esc(t)}</span>`).join(' ')),
  i.c===1||i.exp?pair('到期日',i.exp||'未知'):'',
  i.c===3?pair('保修截止',i.warranty):'',
  i.c===4?pair('上次浇水',i.water):'',
  i.low!=null?pair('补货阈值',esc(i.low+' '+i.unit)):'',
  i.extra?pair(['衣物信息','规格','规格','型号','养护'][i.c]||'补充信息',esc(i.extra)):'',
  clothing&&outfits.some(o=>o.ids.includes(i.id))?pair('已加入',outfits.filter(o=>o.ids.includes(i.id)).map(o=>esc(o.name)).join('、')):'',
  i.note?pair('备注',esc(i.note)):''
 ].join('');
 modal(`<div class="detail">${xBtn()}<section class="visual">${photo(i)}${i.order?btn('receipt:'+id,ico('FileImage',16)+'查看订单截图','link order'):''}</section>
 <section><div class="type">${cat(i.c).name} / ${esc(i.sub)}</div><h2>${esc(i.name)}</h2>
 <div class="flex info">${esc(qty(i))}${expiry(i)?`<em>${expiry(i)}</em>`:''}${label(i)||'<span class="state"><span class="signal"></span>已同步</span>'}</div>
 <dl>${extras}</dl>
 <div class="actions">${btn('edit:'+id,ico('Pencil',16)+'编辑','outline')}
 ${clothing?btn('compose:'+id,ico('Layers',17)+'用它搭配','solid'):stock?btn('consume:'+id,ico('Minus',16)+'用掉 1 '+esc(i.unit),'solid'):i.c===4?btn('water:'+id,ico('Droplets',16)+'今天已浇水','solid'):''}</div></section></div>`,true);
}
const option=(k,v,on)=>`<option value="${esc(k)}" ${on?'selected':''}>${esc(v)}</option>`;
const subs=(j,s)=>cat(j).sub.map(v=>option(v,v,s===v)).join('');
const unitFor=j=>['件','份','包','台','盆'][j]||'件';
const field=(k,name,v='',ph='',type='text',other='')=>`<label>${k}<input name="${name}" type="${type}" placeholder="${esc(ph)}" value="${esc(v)}" ${other}></label>`;
function addForm(i,focusPhoto=false){
 const idx=i?.c??(c>=0?c:categories.length-1);
 const group=i?.sub||sub;
 const fileField=(name,title,ic,has)=>`<label class="upload">${ico(ic,22)}<span>${title}</span><small id="check-${name}">${has?'已有图片，点击替换':'选择图片'}</small><input aria-label="${title}" type="file" name="${name}" accept="image/*"></label>`;
 modal(`${xBtn()}<h2>${i?'编辑物品':'新增物品'}</h2>
 <form id="itemForm" data-id="${i?.id??''}">
 <div class="two uploads">${fileField('image','实物照片','Camera',i?.image||i?.photo!=null)}${fileField('order','订单截图','FileText',i?.order)}</div>
 ${field('物品名称 *','name',i?.name,'比如，浅灰色羊绒围巾','text','required maxlength="60"')}
 <div class="two"><label>分类<select name="category">${categories.map((v,j)=>option(j,v.name,j===idx)).join('')}</select></label>
 <label>子类<select name="sub">${subs(idx,group)}</select></label></div>
 ${field('存放位置','loc',i?.loc??(loc!=='未设位置'?loc:''),'房间 / 柜子 / 层或收纳盒','text','list="known" maxlength="90"')}
 <datalist id="known">${[...new Set(items.map(it=>it.loc))].map(l=>option(l,l,false)).join('')}</datalist>
 <div class="two">${field('购买日期','bought',i?.bought,'','date')}${field('归属','owner',i?.owner??(idx===0?'我':'全家'),'我、全家…')}</div>
 <div class="two">${field('数量','qty',i?.qty??1,'','number','min="0" max="999999" step="0.001" required')}${field('单位','unit',i?.unit||unitFor(idx),'件、瓶、包…','text','required maxlength="8"')}</div>
 ${field('标签','tags',i?.tags,'用空格或逗号分隔')}
 <div id="extras"></div>
 ${field('备注','note',i?.note,'其他想记住的事')}
 <div class="foot"><small>${online?'演示数据，刷新后重置':'主机离线 · 将标为待同步'}</small><button type="submit" class="solid">${ico('Check',16)}${i?'保存更改':'保存物品'}</button></div>
 </form>`);
 const form=$('#itemForm'), fields=form.elements;
 function extras(j){
  $('#extras').innerHTML=`<div class="two">${field(['衣物信息','规格','规格','型号','养护'][j]||'补充信息','extra',i?.extra,['尺码、材质、颜色','如 250 mL','每包规格','品牌与型号','浇水间隔'][j]||'可选')}
  ${[1,8,9,14].includes(j)?field('到期日','exp',i?.exp,'','date'):j===4?field('上次浇水','water',i?.water,'','date'):j===3?field('保修截止','warranty',i?.warranty,'','date'):j===2?field('补货阈值','low',i?.low??'','','number','min="0" step="0.001"'):''}</div>`;
 }
 extras(idx);
 fields.category.onchange=()=>{
  const j=+fields.category.value;
  fields.sub.innerHTML=subs(j);fields.unit.value=unitFor(j);
  if(!i)fields.owner.value=j===0?'我':'全家';extras(j);
 };
 for(const k of ['image','order']){
   fields[k].onchange=()=>{const file=fields[k].files[0];if(file)$('#check-'+k).textContent=file.name;};
 }
 if(focusPhoto)fields.image.focus();
}
function saveItem(f){
 const fd=new FormData(f), val=k=>String(fd.get(k)??'').trim();
 const i=f.dataset.id===''?null:get(f.dataset.id);
 if(!val('name')||!val('unit'))return toast('请填写名称和单位');
 if(val('exp')&&val('bought')>val('exp'))return toast('请核对购买日期与到期日');
 const item={id:i?.id??items.length,c:+val('category'),qty:+val('qty'),low:val('low')?+val('low'):null,pending:!online||uploading};
 for(const key of ['name','sub','loc','bought','unit','owner','tags','exp','extra','note','water','warranty'])item[key]=val(key);
 for(const k of ['image','order'])if(fd.get(k)?.size)item[k]=URL.createObjectURL(fd.get(k));
 if(i)Object.assign(i,item);else items.unshift(item);
 history=[];go('all',item.c);toast(item.pending?'仅保存在本机 · 待同步（模拟）':i?'已更新演示记录':'已加入「'+cat(item.c).name+'」');
}

function settings(){
 modal(`${xBtn()}<h2>模型设置</h2><p class="hint">原型只演示配置流程。问答使用本地示例规则，没有网络请求。请勿输入真实密钥。</p>
 <form id="modelForm">
 ${field('接口地址 · OpenAI 兼容','url',model?.url||'','https://example.com/v1','url','required')}
 ${field('模型名称','model',model?.name||'','输入模型 ID','text','required')}
 <label>API Key<input type="password" disabled placeholder="正式版保存在本机安全存储中"></label>
 <label class="toggle"><input type="checkbox" name="tools" ${model?.tools!==false?'checked':''}>使用只读查询工具</label>
 <div class="foot">${btn('resetModel','清空演示配置','link')}<button type="submit" class="solid">保存演示配置</button></div></form>`);
}
function sync(){
 const queue=pending();
 modal(`${xBtn()}<h2>家庭主机</h2><p class="hint">交互演示 · 可切换主机状态，模拟离线新增与恢复同步。</p>
 <section class="host">${ico('Monitor',30)}<div>客厅电脑 · Windows<small class="state">${status()}</small></div></section>
 <dl>${pair('上次同步',time(lastSync))}${pair('待同步',queue.length+' 条')}</dl>
 ${queue.map(i=>`<div class="queued">${ico('Clock',16)}${esc(i.name)}<span>${i.ids?'搭配':'物品'}</span></div>`).join('')}
 <div class="foot">${btn('toggle',ico(online?'WifiOff':'Wifi',16)+(online?'模拟关机':'恢复连接'),online?'outline':'solid')}
 ${online?btn('retry',ico('RefreshCw',16)+'立即同步','solid'):btn('add',ico('Plus',16)+'离线新增','outline')}</div>`);
}
function syncNow(){
 clearTimeout(timer);
 uploading=true;render();sync();
 timer=setTimeout(()=>{
  if(!online)return;
  uploading=false;pending().forEach(i=>i.pending=false);lastSync=Date.now();
  if(sheet.open&&sheet.querySelector('.host'))sync();
  render();toast('模拟同步完成');
 },1050);
}
function more(){
 modal(`${xBtn()}<h2>我的家</h2><div class="more">${[['categories','LayoutGrid','全部分类'],['places','MapPin','存放位置'],['sync','Server','家庭主机'],['settings','Settings','模型设置']].map(([a,ic,t])=>btn(a,ico(ic)+t+ico('ChevronRight',16),'nav')).join('')}</div>`);
}
document.addEventListener('click',e=>{
 const target=e.target.closest('[data-do]');
 if(!target)return;
 const [a,id]=target.dataset.do.split(':');
 const i=id==null?null:get(id);
 switch(a){
  case 'all':case 'places':case 'categories':case 'looks':case 'home':go(a);break;
  case 'preview':preview=!preview; render();break;
  case 'close':close();break;
  case 'more':more();break;
  case 'settings':settings();break;
  case 'resetModel':model=null;settings();break;
  case 'cat':go('all',+id);break;
  case 'filter':sub=cat(c)?.sub[id]||'';render();break;
  case 'clear':history=[];render();break;
  case 'ask':search(target.textContent.trim());break;
  case 'item':detail(id);break;
  case 'edit':addForm(i);break;
  case 'photo':case 'add':addForm(null,a==='photo');break;
  case 'receipt':modal(`${xBtn()}<h2>订单截图</h2><img class="receipt" src="${esc(i.order)}" alt="订单截图">${btn('item:'+id,ico('ArrowLeft',16)+'返回物品','link')}`);break;
  case 'room':loc=[...new Set(items.map(it=>room(it)[0]))][+id];render();break;
  case 'consume':case 'water':
   if(a==='water')i.water=day();
   else if(i.qty>0)i.qty=Math.max(0,Math.round((i.qty-1)*1000)/1000);
   else return toast('这批已用完');
   i.pending=!online||uploading; history=[];render();detail(id);break;
  case 'compose':chosen=i?[i.id]:[];lookName='';go('compose');break;
  case 'choose':
   lookName=$('#lookName').value;
   chosen=chosen.includes(+id)?chosen.filter(k=>k!==+id):chosen.concat(+id);render();break;
  case 'sync':sync();break;
  case 'toggle':online=!online;
   if(online)syncNow();else{clearTimeout(timer);uploading=false;render();sync()}
   break;
  case 'retry':syncNow();break;
 }
});
document.addEventListener('submit',e=>{
 e.preventDefault();
 const f=e.target;
 switch(f.id){
 case 'ask':{const q=f.elements.question.value.trim();if(q)search(q);break}
 case 'itemForm':saveItem(f);break;
 case 'saveLook':
  const name=$('#lookName').value.trim();if(!name||chosen.length<2)return toast('请命名并选择至少两件衣物');
  outfits.unshift({id:outfits.length,name,ids:[...chosen],pending:!online||uploading});go('looks');toast(online?'搭配已保存':'已保存搭配 · 待同步');break;
 case 'modelForm':
  model={name:f.elements.model.value,url:f.elements.url.value,tools:f.elements.tools.checked};
  close();toast('已临时保存配置 · 演示仍使用本地查找');break;
 }
});
document.addEventListener('input',e=>{
 if(e.target.id==='filter'){
  query=e.target.value;
  $('#cards').innerHTML=grid(groupFilter());$('#tally').textContent=groupFilter().length+' 条';
 }
});
sheet.addEventListener('click',e=>{
 const r=sheet.getBoundingClientRect();
 if(e.target===sheet&&(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom))close();
});
render();
