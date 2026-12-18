const app = document.body.dataset.app
const book = app === 'Libreta'
const iconPath = book
  ? 'libreta/App/Libreta/Resources/Assets.xcassets/AppIcon.appiconset/mac-128.png'
  : 'lienzo/App/LienzoPad/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png'
const names = book ? ['Física II','Álgebra','Botánica','Diario de viaje'] :
  ['Mapa de ideas','Referencias','Identidad visual','Viaje al sur']
const size = [124,32,18,7]
const paths = {
  mac:'M3 5h18v12H3z M1 20h22',
  pad:'M6 2h12q2 0 2 2v16q0 2-2 2H6q-2 0-2-2V4q0-2 2-2 M11 19h2',
  plus:'M12 4v16M4 12h16',
  wifi:'M2 8q10-9 20 0M5 12q7-7 14 0M9 16q3-3 6 0M12 20h.1',
  trash:'M3 6h18M9 6V3h6v3M5 6l1 15h12l1-15M10 10v7M14 10v7',
  sync:'M20 9a8.5 8.5 0 0 0-15-3L3 9m0-5v5h5M4 15a8.5 8.5 0 0 0 15 3l2-3m0 5v-5h-5',
  folder:'M2 5h8l2 3h10v12H2z',
  doc:book?'M5 3h14v18H5z M8 3v18M11 8h5':'M2 4h20v16H2z M6 9h4M14 14h4',
  ok:'M4 12l5 5L20 6'
}
const icon = key => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${paths[key]}"/></svg>`
const hero = `<svg class="hero" viewBox="0 0 520 180" aria-hidden="true">
<g stroke="var(--accent)" stroke-width="2.5" fill="var(--soft)">
<rect x="47" y="38" width="142" height="94" rx="8"/>
<rect x="54" y="45" width="128" height="79" rx="3" fill="white"/>
<path d="M34 132h168q-1 9-14 9H48q-13 0-14-9Z"/>
<rect x="354" y="22" width="102" height="126" rx="10"/>
<rect x="361" y="29" width="88" height="108" rx="5" fill="white"/>
<path d="M396 142h18M198 85H344" stroke-dasharray="3 6"/>
<circle cx="266" cy="85" r="26" fill="var(--accent)"/></g>
<path transform="translate(252 71) scale(1.17)" stroke="white" stroke-width="2" fill="none" d="${paths.sync}"/>
${[118,405].map(x=>`<image href="../../../../${iconPath}" x="${x-22}" y="62" width="44" height="44"/>`).join('')}
<g text-anchor="middle" font-size="13" fill="currentColor"><text x="118" y="168">Mi Mac</text><text x="405" y="168">Mi iPad</text></g></svg>`
const $ = selector => document.querySelector(selector)
const scenario = $('#scenario')
const dialog = $('dialog')
document.querySelectorAll('nav a').forEach(a => a.classList.toggle('active', a.textContent===app))
const button = (text, action, style='') => `<button class="${style}" data-do="${action}">${text}</button>`
const actions = (left,right) => `<div class="actions">${left}${right}</div>`
const primary = (text,action) => button(text,action,'primary')
const desc = (name,detail) => `<span>${name}<small>${detail}</small></span>`
const row = (symbol,title,detail,action='') => `<div class="row">${icon(symbol)}${desc(title,detail)}${action}</div>`
let lowSpace, pending, issue, page, linked, paused, selected, saved, mode, savedMode, resolution, timer, progress, message, trash
function start(n=0){
  names.length=size.length=4
  issue=[3,4,5].includes(n)?n:2
  pending=false
  lowSpace=n===7
  linked=n!==0
  paused=false
  saved=selected=n>1&&!lowSpace?[0,1,2]:[]
  mode=savedMode=n>1&&!lowSpace?'folder':'individual'
  resolution='both'
  trash=true
  if(lowSpace){selected=[0,1,2];mode='folder'}
  show(n)
}
function show(n, note=''){
  clearInterval(timer)
  page=scenario.selectedIndex=n
  message=note
  progress=null
  render()
}
function render(){
  $('aside').inert=progress!==null
  $('aside').innerHTML=`<div class="brand"><img src="../../../../${iconPath}" alt="">${app}</div>
    <small>Este dispositivo</small>${row('mac','Mi Mac','32 GB disponibles')}
    <small>Mis dispositivos</small>
    ${linked?button(icon('pad')+desc('Mi iPad',issue===5?'Sin conexión':paused?'En pausa':'En la red local'),'device',page!==6?'active':''):''}
    ${button(icon('plus')+(linked?'Vincular otro':'Vincular dispositivo'),'pair',linked?'':'active')}
    ${button(icon('trash')+'Papelera','trash',page===6?'active':'')}`
  const [title,body,controls]=[pair,selection,overview,conflict,incompatible,offline,bin,selection][page]()
  $('article').innerHTML=`<div class="status">${icon(page===6?'trash':'wifi')}${page===6?'Biblioteca':page===5?'Red no disponible':'Red local · Casa'}</div>
    <h1>${title}</h1><div class="content">${body}${message?`<div class="notice">${message}</div>`:''}</div>${controls}`
}
function pair(){
  return ['Vincular mi iPad',`<p>Con la red local autorizada en ambos dispositivos, comprobá que los códigos coincidan.</p>
    ${hero}<div class="center"><small>Código de verificación</small><div class="code">482 193</div>
    <small>Vincular no comparte archivos. Elegí el contenido en el siguiente paso.</small></div>`,
    actions(button('No coinciden','reject'),primary('Los códigos coinciden','accept'))]
}
function estimates(){
  const mac=selected.includes(0)?124:0
  const pad=selected.reduce((sum,i)=>i===0?sum:sum+size[i],0)
  return [
    {name:'Mi Mac',download:mac,peak:mac?mac+30:0,free:32000},
    {name:'Mi iPad',download:pad,peak:pad?pad+20:0,free:lowSpace?60:8000}
  ]
}
function selection(){
  const check=(label,key,detail,symbol)=>`<label class="row"><input type="checkbox" value="${key}" ${(typeof key==='number'?selected.includes(key):mode===key)?'checked':''}>${icon(symbol)}${desc(label,detail)}</label>`
  const capacity=estimates()
  const blocked=capacity.some(item=>item.peak>item.free)
  return ['Qué sincronizar',`<p>Ambos dispositivos podrán editar, restaurar y eliminar lo seleccionado. Quitar el acceso conserva las copias locales.</p>
    ${check('Toda la biblioteca','all','Incluye contenido nuevo','doc')}
    ${check(book?'Universidad':'Diseño','folder',book?'Carpeta y subcarpetas':'Tablero y subtableros','folder')}
    ${names.map((name,i)=>`<div style="margin-left:${i===3?0:24}px">${check(name,i,size[i]+' MB','doc')}</div>`).join('')}
    <div class="notice">${capacity.map(({name,download,peak,free})=>`<div><b>${name}</b> · Descarga ${download} MB · Necesita ${peak} MB · Libres ${free} MB
    ${peak>free?`<strong>Faltan ${peak-free} MB. Reducí la selección o liberá espacio.</strong>`:''}</div>`).join('')}
    <small>El espacio necesario incluye archivos temporales.</small></div>`,
    actions(button('Cancelar','device'),blocked?'<button disabled>Sin espacio</button>':primary(selected.length?'Revisar acceso':'Guardar sin sincronizar','save'))]
}
function overview(){
  const running=progress!==null

  return [running?'Sincronizando…':pending?'Cambios pendientes':paused?'Sincronización en pausa':saved.length?'Al día con mi iPad':'Mi iPad vinculado',
    `<p>${running?'Mantené ambas apps abiertas.':saved.length?'Último encuentro · hace un momento':'Elegí contenido para empezar.'}</p>
    ${running?'<progress max="100" value="'+progress+'"></progress><small id="percent">'+progress+' %</small>':''}
    ${row('folder','Contenido sincronizado',savedMode==='all'?'Toda la biblioteca':savedMode==='folder'?(book?'Universidad':'Diseño'):'Selección individual',running?'':button('Editar','edit','link'))}
    ${saved.map(i=>row('doc',names[i],size[i]+' MB',icon(running||pending?'sync':'ok'))).join('')}
    ${running?'':row('sync','Sincronización automática',paused?'En pausa':'Con ambas apps abiertas',button(paused?'Reanudar':'Pausar','pause','link'))}`,
    running?actions(button('Cancelar','cancel'),''):actions(button('Olvidar dispositivo','forget'),saved.length?primary('Sincronizar ahora','sync'):primary('Elegir contenido','edit'))]
}
function conflict(){
  const previews=['Mi Mac','Mi iPad'].map((device,i)=>{
    const piece=book?`<div class="sheet">Energía cinética<br>Ec = ½ mv²<br>${i?'v = 4 m/s':'v = 2 m/s'}</div>`:
      `<div class="board"><div>Idea principal<br><b>${i?'Taller de otoño':'Festival de otoño'}</b></div></div>`
    return button(piece+desc(device,i?'Hoy, 14:38':'Hoy, 14:32'),'pick'+i,resolution===String(i)?'active':'')
  }).join('')
  return ['Revisar versiones',`<p>${names[0]} · Ambas versiones están guardadas en esta Mac. Podés decidir sin conexión. Se editó la misma ${book?'página':'tarjeta'} en ambos dispositivos.</p>
    <div class="preview">${previews}</div>${button('Conservar ambas','both',resolution==='both'?'active':'')}
    <p>${resolution==='both'?'Se guardarán dos documentos independientes.':'La otra versión quedará archivada.'}</p>`,
    actions(button('Más tarde','defer'),primary('Aplicar decisión','resolve'))]
}
function incompatible(){
  return ['Actualización necesaria',`<p>Mi iPad todavía no reconoce un tipo de elemento de ${app}.</p>
    ${row('doc',names[0],'Pendiente · imagen v2')}
    <div class="notice">Actualizá ${app} en mi iPad para sincronizar este documento. Ambas versiones siguen intactas.</div>
    ${row('ok',names[1],'Al día')}${row('ok',names[2],'Al día')}`,
    actions(button('Reintentar','retry'),primary('Simular actualización','upgrade'))]
}
function offline(){
  return ['Mi iPad está sin conexión',`<p>Los cambios están guardados en esta Mac.</p>${hero}
    <p>Conectá ambos dispositivos a la misma red o al punto de acceso de tu teléfono. Permití el acceso a la red local y abrí ${app} en ambos.</p>`,
    actions(button('Reintentar','retry'),primary('Simular reconexión','sync'))]
}
function bin(){
  return ['Papelera',`<p>Las eliminaciones se conservan durante 30 días en cada dispositivo.</p>
    ${trash?row('doc',names[3],'Quedan 26 días',button('Restaurar','restore','link')):'La papelera está vacía.'}`,
    actions(button('Volver','device'),'')]
}
function sync(){
  pending=false
  const previous=page
  show(2)
  progress=0
  render()
  timer=setInterval(()=>{
    progress+=5
    $('progress').value=progress
    $('#percent').textContent=progress+' %'
    if(progress>=100) {pending=false; issue=2; show(2,previous===4?'Compatibilidad verificada. Documento actualizado.':'Sincronización completada.')}
  },100)
}
function confirmAction(title,body,label,action){
  dialog.innerHTML=`<h2>${title}</h2><p>${body}</p>${actions(button('Cancelar','close'),primary(label,action))}`
  dialog.showModal()
}
function edit(){
  selected=[...saved]
  mode=savedMode
  show(1)
}
const commands={
  device:()=>show(linked?issue:0),
  pair:()=>linked?confirmAction('Vincular otro dispositivo','El prototipo muestra un vínculo a la vez. Se reiniciará la simulación.','Reiniciar','restart'):start(),
  restart:()=>start(),
  reject:()=>show(0,'Vinculación cancelada. No se compartió ningún archivo.'),
  accept:()=>{linked=true; edit()},
  edit,
  save:()=>{
    if(estimates().some(item=>item.peak>item.free))return
    const expanded=selected.some(i=>!saved.includes(i)) ||
      (mode==='all' && savedMode!=='all') ||
      (mode==='folder' && savedMode==='individual')
    if(!expanded)return commands.approve()
    const scope=mode==='all'?'Toda la biblioteca, incluido el contenido futuro':mode==='folder'?
      (book?'Universidad y sus subcarpetas':'Diseño y sus subtableros'):selected.map(i=>names[i]).join(', ')
    confirmAction('Confirmar en mi iPad',scope+'. Los cambios se sincronizarán en ambos sentidos. Podés revocar el acceso en cualquiera de los dispositivos.','Aprobar en mi iPad','approve')
  },
  approve:()=>{saved=[...selected]; savedMode=mode; saved.length?sync():show(2,'Sin acceso a documentos. Las copias locales se conservan.')},
  sync,
  pause:()=>{paused=!paused; render()},
  forget:()=>confirmAction('¿Olvidar mi iPad?','Se revocará el acceso. Las copias locales seguirán disponibles.','Olvidar','restart'),
  cancel:()=>{pending=true; show(issue,'Transferencia cancelada. Cambios pendientes para el próximo intento.')},
  trash:()=>show(6),
  restore:()=>{trash=false; show(6,names[3]+' se restauró en la biblioteca.')},
  retry:()=>show(page,page===4?'Mi iPad aún requiere una actualización.':'No se encontró mi iPad. Revisá si la red permite conexiones entre dispositivos.'),
  upgrade:sync,
  pick0:()=>{resolution='0';render()},
  pick1:()=>{resolution='1';render()},
  both:()=>{resolution='both';render()},
  defer:()=>show(3,'Revisión pendiente. Los demás documentos siguen al día.'),
  resolve:()=>{
    if(resolution==='both'){
      names[4]=names[0]+' · iPad'
      size[4]=size[0]
      saved.push(4)
    }
    issue=2
    show(2,resolution==='both'?'Se conservaron las dos versiones.':'Se aplicó la versión de '+(resolution==='0'?'mi Mac':'mi iPad')+'. La otra quedó archivada.')
  },
  close:()=>{}
}
document.addEventListener('click',event=>{
  const target=event.target.closest('[data-do]')
  if(!target)return
  if(dialog.open)dialog.close()
  commands[target.dataset.do]()
})
$('article').onchange=event=>{
  const {value,checked}=event.target
  if(value==='all'||value==='folder'){
    mode=checked?value:'individual'
    selected=checked?(value==='all'?names.map((_,i)=>i):[0,1,2]):[]
  }else{
    mode='individual'
    const id=Number(value)
    selected=checked?[...selected,id].sort():selected.filter(i=>i!==id)
  }
  render()
  $(`input[value="${value}"]`).focus()
}
scenario.onchange=()=>start(scenario.selectedIndex)
$('#reset').onclick=()=>start()
start()
