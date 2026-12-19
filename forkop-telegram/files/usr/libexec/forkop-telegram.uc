// SPDX-License-Identifier: GPL-2.0-or-later
// Forkop Telegram service. Owner input uses typed parsers and native APIs.
let fs=require("fs"), dir="/etc/forkop-telegram/", tmp="/tmp/forkop-telegram/";
let owner=trim(fs.readfile(dir+"owner")||"");
let mode=ARGV[0], token=trim(fs.readfile(dir+"token")||"");
let botUsername="";
let deviceName=substr(replace(trim(fs.readfile("/proc/sys/kernel/hostname")||"OpenWrt"),/[[:cntrl:]]/g,""),0,48)||"OpenWrt";
let lanAddress=null;
let pending=null, offset=0, started=time(), alertState="", failures=0,mid=null,backgroundEdit=false;
let applySubscription;
function parse(raw){try{return json(raw);}catch(e){return null;}}
function cmd(c){
 let f=fs.popen(c+" 2>/dev/null","r");
 if(!f)return null;
 let r=f.read("all"), rc=f.close();
 return rc==0?parse(r):null;
}
let transport=mode=="run"?tmp:tmp+"setup/";
function defaultListenAddress(){
 if(lanAddress==null){
  let lan=cmd("ifstatus lan"),candidate=lan?.["ipv4-address"]?.[0]?.address;
  lanAddress=require("core.ip").valid_ip(candidate||"")?candidate:"127.0.0.1";
 }
 return lanAddress;
}
function api(method,body){
 if(!match(method,/^[a-zA-Z]+$/))return null;
 let payload=sprintf("%J",body);
 if(fs.writefile(transport+"request",payload)!=length(payload))return null;
 let limit=method=="getUpdates"?29:method=="answerCallbackQuery"?4:12;
 let answer=cmd("curl -s --proto '=https' --connect-timeout 5 --max-time "+limit+" --config "+transport+"curl-"+method+" -H 'Content-Type: application/json' --data-binary @"+transport+"request");
 fs.unlink(transport+"request");
 return answer;
}
function configure(){
 if(!match(token,/^[0-9]+:[a-zA-Z0-9_-]{30,}$/))exit(2);
 if(!fs.stat(tmp))fs.mkdir(tmp,0700);
 fs.chmod(tmp,0700);
 if(!fs.stat(transport))fs.mkdir(transport,0700);
 for(let m in ["getMe","deleteMessage","getFile","getWebhookInfo","getUpdates","sendMessage","editMessageText","answerCallbackQuery","setMyCommands","sendDocument","sendPhoto"]){
  let cfg='url = "https://api.telegram.org/bot'+token+'/'+m+'"\n';
  if(fs.writefile(transport+"curl-"+m,cfg)!=length(cfg))exit(3);
  fs.chmod(transport+"curl-"+m,0600);
 }
}
function allowed(u){
 let q=u.callback_query,m=q?.message||u.message,from=q?.from||u.message?.from;
 return !!(owner!="" && m?.chat?.type=="private" && from && !from.is_bot &&
  ""+from.id==owner && ""+m.chat.id==owner && (!q || m.from?.is_bot));
}
function awaitTelegram(persistent,request,pause){
 let me,hook;
 for(let trial=0;persistent||trial<5;trial++){
  if(!me?.ok)me=request("getMe",{});
  if(me?.ok&&(!me.result?.is_bot||!match(me.result?.username||"",/^[A-Za-z0-9_]+$/)))return null;
  if(index([401,403,404],me?.error_code)>=0)return null;
  if(!hook?.ok)hook=request("getWebhookInfo",{});
  if(hook?.ok&&hook.result?.url!="")return null;
  if(index([401,403,404],hook?.error_code)>=0)return null;
  if(me?.ok&&hook?.ok)return me;
  pause();
 }
 return null;
}
let callbackPrefix="s1:";
let callbackInstance=trim(fs.readfile("/proc/sys/kernel/random/uuid")||""),
 callbackCounter=0,callbackRefs={},callbackSlots=[];
function encodeCallback(action){
 let data=callbackPrefix+action;
 if(length(data)<=64)return data;
 let key="@"+callbackInstance+"_"+(++callbackCounter),slot=callbackCounter%2048;
 if(callbackSlots[slot])delete callbackRefs[callbackSlots[slot]];
 callbackSlots[slot]=key;
 callbackRefs[key]=action;
 return callbackPrefix+key;
}
function decodeCallback(data){
 if(substr(data,0,length(callbackPrefix))!=callbackPrefix)return null;
 let action=substr(data,length(callbackPrefix));
 return substr(action,0,1)=="@"?callbackRefs[action]:action;
}
function button(t,d,style){
 let result={text:t,callback_data:encodeCallback(d)};
 if(style)result.style=style;
 return result;
}
let uci=require("uci"),live="/etc/config/forkop", work=tmp+"draft/",saved=dir+"saved",base=tmp+"base",draft=work+"forkop",seq=0;
let lists=["ai","chatgpt","claude","cloudflare","discord","facebook","gemini","github","google_play","instagram","roblox","spotify","supercell","telegram","tiktok","twitch","whatsapp","x","youtube","ads","ru_blocked_all","ru_blocked_rkn","ru_blocked_geo","ru_only","ua_blocked"];
let names=["ИИ","ChatGPT","Claude","Cloudflare","Discord","Facebook","Gemini","GitHub","Google Play","Instagram","Roblox","Spotify","Supercell","Telegram","TikTok","Twitch","WhatsApp","X (Twitter)","YouTube","Реклама","RU · все","RU · РКН","RU · гео","Только RU","UA Blocked"];
function menu(){
 return [
  [button("Секции","sections"),button("VPN-сервер","vpn")],
  [button("Настройки","settings"),button("Статус","status")],
  [button("Дашборд","dashboard","primary"),button("Мониторинг","monitor")],
  [button("Логи","logs"),button("Компоненты","components")],
  [button("⏻ Перезагрузить роутер","router","danger")]
 ];
}
function esc(v){
 return replace(replace(replace(""+v,/&/g,"&amp;"),/</g,"&lt;"),/>/g,"&gt;");
}
function send(text,rows,html){
 if(mode=="test"){
  if(type(text)!="string"||!length(text))die("bad text");
  for(let row in (rows||menu()))for(let b in row)if(!b.url&&!b.copy_text&&(!length(b.callback_data)||length(b.callback_data)>64))die("button");
  print(substr(text,0,index(text,"\n")>0?index(text,"\n"):length(text)),"\n");return {ok:true};
 }
 let body={chat_id:owner,parse_mode:"HTML",link_preview_options:{is_disabled:true},text:html?text:"<b>Forkop</b>  ·  "+esc(deviceName)+"\n\n"+esc(text),reply_markup:{inline_keyboard:rows||menu()}};
 if(mid){
  let res=api("editMessageText",{...body,message_id:mid});
  if(!res)res=api("editMessageText",{...body,message_id:mid});
  if(res?.ok||index(res?.description||"","message is not modified")>=0)return res;
  if(backgroundEdit)return res;
 }
 return api("sendMessage",body);
}
function card(title,text,rows){
 let now=localtime();
 return send("<b>"+esc(title)+"</b>  ·  "+esc(deviceName)+"\n\n"+esc(text)+
  sprintf("\n\n<i>%02d:%02d:%02d</i>",now.hour,now.min,now.sec),rows,true);
}
function actionName(a){return a=="connection"?"VPN":a=="bypass"?"Напрямую":a=="block"?"Блокировка":a;}
function label(t,limit){
 let n=0;
 for(let i=0;i<length(t);i++){
  if((ord(t,i)&192)==128)continue;
  if(++n>(limit||20))return substr(t,0,i)+"…";
 }
 return t;
}
function proxies(){
 let a=cmd("forkop clash_api GET /proxies");
 return a?.status==200?parse(a.body)?.proxies:null;
}
function node(t){
 let title=split(split(t||"","/")[-1]," →")[0];
 if(!title||match(title,/[\r\n]|[A-Za-z0-9_-]{28}/)||length(title)>58)return "Узел подписки";
 return title;
}
function size(n){
 return n>=1073741824?sprintf("%.2f ГиБ",n/1073741824):sprintf("%.1f МиБ",n/1048576);
}
function activeRoutes(p,sections){
 if(!p)return [];
 let out=[];
 let consider=v=>{
  if(v.enabled=="0"||v.action!="connection")return;
  let name=v.label||v[".name"],selected=p?.[name]?.now;
  if(!selected)return;
  let nested=p[selected]?.now;
  push(out,{name,selected,nested});
 };
 if(sections)for(let v in sections)consider(v);
 else uci.cursor().foreach("forkop","section",consider);
 return out;
}
function routeCaption(route,limit){
 return route?label(node(route.selected)+(route.nested&&route.nested!=route.selected?" → "+node(route.nested):""),limit||60):"нет данных";
}
function home(){
 let service=cmd("forkop get_ui_state")?.service?.forkop,wan=cmd("ifstatus wan");
 let state=!service||!wan?"⚪ Статус недоступен":
  !service.running?"🟠 Служба остановлена":!wan.up?"🔴 Нет связи с WAN":"🟢 В сети";
 let current=service?.running?activeRoutes(proxies())[0]:null;
 return send("<b>Forkop</b> · "+esc(deviceName)+"\n\n<blockquote>"+esc(state)+
  (current?"\n<b>VPN</b> · "+esc(routeCaption(current,32)):"")+"</blockquote>",menu(),true);
}
function status(){
 let s=cmd("forkop check_service"),wan=cmd("ifstatus wan"),p=proxies();
 let active=activeRoutes(p),m=s?.memory;
 let lines=map(slice(active,0,6),route=>label(route.name,26)+" · "+routeCaption(route));
 return "Forkop: "+(s?.running?"работает":s?"остановлен":"нет данных")+
 "\nWAN: "+(wan?.up?"подключён":"нет связи")+
 (length(lines)?"\nVPN\n"+join("\n",lines)+(length(active)>6?"\nЕщё секций: "+(length(active)-6):""):"\nVPN: нет данных")+
 (m?sprintf("\nДоступно памяти: %.0f МиБ",m.available_kb/1024):"")+
 (s?sprintf("\nРоутер работает %d ч %d мин",int(s.router_uptime/3600),int(s.router_uptime/60)%60):"");
}
function nodes(){
 let p=proxies(),route=activeRoutes(p)[0],g=route?p?.[route.selected]:null,r=[];
 if(!length(g?.all||[]))return "У группы нет доступных узлов.";
 for(let t in g.all){
  let v=p[t]?.history?.[-1]?.delay;
  push(r,(t==g.now?"● ":"○ ")+node(t)+" · "+(v?v+" мс":"нет замера"));
 }
 return "Выбрано  ·  "+routeCaption(route)+"\n\nЗадержка узлов группы\n"+join("\n",r);
}
function dns(){
 let d=cmd("forkop check_dns");
 if(!d)return "Диагностика DNS недоступна.";
 return "Серверы: "+d.main.servers+"\nОсновной DNS: "+(d.main.answered?d.main.ms+" мс":"не отвечает")+
 "\nЛокальный DNS: "+(d.local.answered?d.local.ms+" мс":"не отвечает");
}
function traffic(){
 let a=cmd("forkop clash_summary"),v=parse(a?.body);
 return v?sprintf("Соединений: %d\n↓ Принято: %s\n↑ Отправлено: %s\nС момента запуска sing-box",v.connections,size(v.downloadTotal),size(v.uploadTotal)):"Нет данных о трафике.";
}
function routes(){
 let d=cmd("forkop check_traffic");
 return "FakeIP: "+(d?.router?.fakeip?"работает":"не подтверждён")+
 "\nВыход через VPN: "+(d?.exit?.answered?"доступен":"не подтверждён");
}
function validConfirm(k,now){return pending!=null && k==pending.code && now<=pending.until;}
function back(){return [button("‹ Главное меню","menu")];}
function write(path,data){
 if(!length(data)||fs.writefile(path+".new",data)!=length(data))die("write");
 fs.chmod(path+".new",0600);if(!fs.rename(path+".new",path))die("rename");
}
function initDraft(){
 if(!fs.stat(work))fs.mkdir(work,0700);
 if(!fs.stat(work+"delta"))fs.mkdir(work+"delta",0700);
 let raw=fs.readfile(live),current=fs.readfile(draft),previous=fs.readfile(base);
 if(!raw)die("live config unavailable");
 if(current&&(current!=previous||previous==raw))return;
 let prior=fs.readfile(saved+".base")==raw?fs.readfile(saved):null;
 write(draft,prior||raw);
 write(base,raw);
}
function cursor(){
 initDraft();let c=uci.cursor(work,work+"delta");
 if(!c.load("forkop"))die("draft");return c;
}
function items(c,kind){
 let r=[];c.foreach("forkop",kind,function(v){push(r,v);});return r;
}
function secList(c){return items(c,"section");}
function draftNotice(){
 if(fs.readfile(base)!=fs.readfile(live))
  return "Конфигурация изменилась в LuCI или вне бота. Черновик сохранён, его применение заблокировано.";
 return fs.readfile(base)!=fs.readfile(draft)?"Есть изменения в черновике.":null;
}
function reset(){for(let file in [draft,base,saved,saved+".base"])fs.unlink(file);}
function saveDraft(){write(saved,fs.readfile(draft));write(saved+".base",fs.readfile(base));}
let applyRouteReport;
function applyDraft(){
 if(mode!="run")return "Проверка без применения";
 if(system("test -z \"$(uci changes forkop)\"")!=0||fs.readfile(base)!=fs.readfile(live))
  return "Конфигурация изменилась вне бота. Сбросьте черновик и проверьте LuCI.";
 let raw=fs.readfile(draft),old=fs.readfile(live);
 if(raw==old)return "Изменений нет.";
 let c=cursor(),active=filter(secList(c),x=>x.action=="connection"&&x.enabled!="0");
 write(dir+"before-apply",old);write(live,raw);
 let rc=system("/etc/init.d/forkop reload on_config_change >/dev/null 2>&1");
 let current=rc==0?proxies():null;
 let selectorsOk=!length(active)||length(filter(active,x=>current?.[x.label||x[".name"]]))>0;
 if(rc==0 && cmd("forkop get_status")?.running && selectorsOk &&
    (api("getMe",{})?.ok||api("getMe",{})?.ok)){
  let checks=applyRouteReport(active,proxies()||current);
  reset();return "Изменения применены. Forkop работает."+checks;
 }
 write(live,old);
 let ok=system("/etc/init.d/forkop reload on_config_change >/dev/null 2>&1")==0 && cmd("forkop get_status")?.running;
 return ok?"Проверка не прошла. Прежняя конфигурация восстановлена.":"Файл восстановлен. Проверьте запуск Forkop в LuCI.";
}
function sections(note){
 let c=cursor(),all=secList(c),rows=[];
 let lines=[note||"Правила маршрутизации проверяются сверху вниз."];
 let notice=draftNotice();
 if(notice)push(lines,notice);
 if(!length(all))push(lines,"Секций пока нет.");
 for(let i=0;i<length(all);i++){
  let v=all[i],id=v[".name"],enabled=v.enabled!="0";
  let suffix=length(all)>1?" "+(i+1):"";
  let action=({connection:"Connection",bypass:"Bypass",block:"Block",dns:"DNS"})[v.action]||v.action||"—";
  push(lines,"\n"+(suffix?i+1+". ":"")+(v.label||id), (enabled?"☑ Включено":"☐ Выключено")+"  ·  Действие: "+action);
  push(rows,[button((enabled?"☑ Включено":"☐ Включить")+suffix,"toggle:"+id)]);
  push(rows,[button("☰ Порядок"+suffix,"move:"+id),button("Изменить"+suffix,"edit:"+id),button("Удалить"+suffix,"delete:"+id)]);
 }
 push(rows,[button("＋ Добавить","add")]);
 push(rows,[button("Сохранить и применить","apply")]);
 push(rows,[button("Сохранить","save"),button("Сброс","reset")],back());
 return card("🗂 Секции",join("\n",lines),rows);
}
function ask(action,text){
 pending={code:"yes"+seq,until:time()+45,action};
 let cancel=type(action)=="object"?"dashboard":"sections";
 if(action?.subscription)cancel="subs";
 if(action?.service)cancel="status";
 if(action?.vpnAction)cancel="vpnedit:"+action.id;
 if(action?.sectionJob||action?.formJob)cancel="edit:"+split(action.sectionJob||action.formJob,":")[1];
 if(action?.supportAction)cancel=index(["disconnect","disconnectMatching"],action.supportAction)>=0?"monitor":
  action.supportAction=="installerStop"?"componentjob":
   index(["installer","installerRemove"],action.supportAction)>=0?"components":action.supportAction=="rawlog"?"logs":"status";
 if(action?.importJob||action?.exportJob)cancel="configbackup";
 if(action?.dnsClear)cancel="dnshosts";
 if(action?.ovpnJob)cancel="ntedit:"+action.ovpnJob;
 if(action?.dashLink||action?.dashPin)cancel="dnode:"+(action.dashLink||action.dashPin).ref;
 return card("Подтверждение",text+"\n\nНа решение есть 45 секунд.",[
  [button("Подтвердить",pending.code),button("Отмена",cancel)],back()]);
}
function listOf(x){return type(x)=="array"?x:x?[x]:[];}
let fields={destinations:"Домены и IP",ports:"Порты",source_ip_cidr:"Только для устройств",fully_routed_ips:"Весь трафик устройств"};
let editing=null,routeFields,routeActions,routePanel,routeInput,conditionDeviceCard;
function hasRuleFilters(v){
 for(let f in ["community_lists","destinations","rule_set","rule_set_with_subnets","ports"])
  if(length(v[f]||[])&&(f!="ports"||v.action!="dns"))return true;
 return false;
}
function hasRules(v){return hasRuleFilters(v)||length(v.fully_routed_ips||[])>0;}
function deviceCondition(f){return f=="source_ip_cidr"||f=="fully_routed_ips";}
function conflict(a,l){
 let rkn=["youtube","discord","facebook","instagram","x","telegram","whatsapp","roblox"];
 let geo=["chatgpt","claude","gemini","spotify","supercell","tiktok"];
 let covers={ru_blocked_rkn:rkn,ru_blocked_geo:geo,ru_blocked_all:[...rkn,...geo,"ru_blocked_geo","ru_blocked_rkn"]};
 for(let x in a)if(index(covers[x]||[],l)>=0||index(covers[l]||[],x)>=0)return x;
 return null;
}
function editor(c,v,op,page,note){
 let id=v[".name"],route=op=="edit",a=listOf(v.community_lists);
 let rows=[[button((route?"● ":"")+"Маршрут","edit:"+id),button((route?"":"● ")+"Условия","cond:"+id)]];
 let lines=[route?"Маршрут":"Условия"];
 if(note)push(lines,note);
 let notice=draftNotice();
 if(notice)push(lines,notice);
 if(route){
  let children=function(t){return filter(items(c,t),x=>x.section==id);};
  push(lines,"\n"+(v.enabled=="0"?"⚪ Выключено":"🟢 Включено"),"Имя секции: "+(v.label||id),"Действие: "+(v.action=="connection"?"Connection · VPN":actionName(v.action)));
  if(v.action=="connection"){
   let subs=map(children("subscription_url"),x=>label(x.tag||x[".name"]));
   let nets=map(children("section_interface"),x=>label(x.name||x[".name"]));
   let tests=map(children("urltest"),x=>label(x.name||x[".name"]));
   let fallback=map(children("fallback_group"),x=>label(x.name||x[".name"]));
   push(lines,"\nURI подключения: "+(length(children("connection_link"))||"нет"),"Подписка: "+(join(", ",subs)||"нет"),"Сетевой интерфейс: "+(join(", ",nets)||"не выбран"),"URLTest: "+(join(", ",tests)||"нет"),"Fallback: "+(join(", ",fallback)||"нет"));
  }
  push(rows,[button(v.enabled=="0"?"☐ Включить":"☑ Включено","flip:"+id)]);
  push(rows,[button("Имя секции","route:"+id+":name"),button("Действие","route:"+id+":action")]);
  if(v.action=="connection"){
   push(rows,[button("URI подключения","route:"+id+":uri"),button("Подписка","route:"+id+":sub")]);
   push(rows,[button("Сетевой интерфейс","route:"+id+":net")],[button("Туннели","ntlist:"+id),button("JSON-выходы","jsonlist:"+id+":o")],[button("URLTest и Fallback","group:"+id)]);
  }
  if(v.action=="dns")push(rows,[button("Настроить DNS","dnsform:"+id)]);
 }else if(op=="builtin"){
  let p=int(page||0);if(!(p>=0&&p<3))p=0;
  push(lines,"Встроенные списки  ·  "+(p+1)+" / 3\nВыбрано: "+length(a));
  for(let i=p*10;i<length(lists)&&i<p*10+10;i+=2){
   let row=[];
   for(let j=i;j<i+2&&j<length(lists);j++)push(row,button((index(a,lists[j])>=0?"✓ ":"○ ")+names[j],"list:"+id+":"+lists[j]));
   push(rows,row);
  }
  let nav=[];
  if(p>0)push(nav,button("‹ Назад","builtin:"+id+":"+(p-1)));
  if(p<2)push(nav,button("Далее ›","builtin:"+id+":"+(p+1)));
  push(rows,nav,[button("Все условия","cond:"+id)]);
 }else{
  push(lines,"\nВстроенные списки · "+length(a),join(", ",map(a,x=>index(lists,x)<0?x:names[index(lists,x)]))||"Не выбраны","");
  push(rows,[button("Встроенные списки · "+length(a),"builtin:"+id+":0")]);
  for(let f in ["destinations","ports","source_ip_cidr","fully_routed_ips"]){
   if(v.action=="dns"&&f=="ports")continue;
   let values=listOf(v[f]);
   push(lines,fields[f]+": "+(length(values)?join(", ",map(slice(values,0,3),x=>label(x)))+(length(values)>3?" …":""):"—"));
   push(rows,[button(fields[f],"field:"+id+":"+f)]);
  }
  let ruleCount=length(listOf(v.rule_set))+length(listOf(v.rule_set_with_subnets));
  push(lines,"Наборы правил: "+ruleCount);
  push(rows,[button("Наборы правил · "+ruleCount,"rulesets:"+id)]);
 }
 if(fs.readfile(base)!=fs.readfile(draft)){
  if(op!="builtin")push(rows,[button("Сохранить","save"),button("Сброс","reset")],[button("Сохранить и применить","apply")]);
 }
 push(rows,[button("Все секции","allsec"),button("Главное меню","menu")]);
 return card("Секция: "+(v.label||id),join("\n",lines),rows);
}
function inputCondition(v,f){
 if(index(keys(fields),f)<0)return sections();
 let id=v[".name"],dest=f=="destinations";
 editing={id,f,until:time()+180};
 let rows=[];
 if(v[f])push(rows,[button("Очистить в черновике","clearfield:"+id+":"+f)]);
 push(rows,[button("Отмена","cond:"+id)]);
 return card(fields[f], "Сейчас: "+(join(", ",listOf(v[f]))||"не задано")+"\n\nПришлите новый список через пробел или по строкам в течение 3 минут. Он заменит это поле в черновике.\nПример: "+(dest?"example.org regex:^api[.]example[.]org$":f=="ports"?"80 443 8000-8100":"192.168.1.25"),rows);
}
function setField(id,f,text,clear,devicePage){
 let c=cursor(),v=filter(secList(c),x=>x[".name"]==id)[0];
 if(!v||index(keys(fields),f)<0)return sections();
 let picked=devicePage!=null;
 let fail=function(t){return picked?conditionDeviceCard(id,f,devicePage,t):editor(c,v,"cond",0,t);};
 let rule=require("config.rule"),values=[],devices=deviceCondition(f);
 if(!clear){
  if(type(text)!="array"&&(length(text)>1800||match(text,/:\/\//)))return fail("Проверьте формат. Поле не изменено.");
  for(let x in (type(text)=="array"?text:rule.text_list_values(text,"comma-space"))){
   if(devices&&x=="@system"){if(index(values,x)<0)push(values,x);continue;}
   let d=rule.destination_kind_value(x);
   if(f=="ports"){x=rule.normalize_port_condition_value(x);if(!x)return fail("Неверный порт.");}
   else if(!d||(f!="destinations"&&d.kind!="ip_cidr")||(v.action=="dns"&&f=="destinations"&&d.kind=="ip_cidr"))return fail("Проверьте адреса. Поле не изменено.");
   if(d?.kind=="domain_regex"){
    try{require("singbox.urltest").compile(d.value);}
    catch(e){return fail("Некорректное выражение regex:. Поле не изменено.");}
   }
   if(index(values,x)<0)push(values,x);
  }
  if(!length(values))return fail("Список пуст.");
 }
 let candidate={...v};candidate[f]=clear?null:values;
 let other=f=="source_ip_cidr"?"fully_routed_ips":"source_ip_cidr",moved=false;
 if(devices&&!clear){
  let previous=listOf(v[other]),selected=map(values,x=>lc(x));
  let remaining=filter(previous,x=>index(selected,lc(x))<0);
  moved=length(previous)!=length(remaining);
  if(moved)candidate[other]=remaining;
 }
 if(length(candidate.source_ip_cidr||[])&&!hasRuleFilters(candidate))
  return fail("Для «Только для устройств» сначала добавьте домен, встроенный список, набор правил или порт.");
 if(!hasRules(candidate)&&v.enabled!="0")return fail("Сначала укажите условия маршрутизации.");
 if(clear)c.delete("forkop",id,f);
 else if(!c.set("forkop",id,f,f=="destinations"?join("\n",values):values))die("set");
 if(moved){
  if(length(candidate[other])){if(!c.set("forkop",id,other,candidate[other]))die("device condition");}
  else c.delete("forkop",id,other);
 }
 if(!c.commit("forkop"))die("commit");
 let note=moved?"Совпавшие адреса перенесены из другого условия в черновике.":"Изменено в черновике.";
 return picked?conditionDeviceCard(id,f,devicePage,note):editor(cursor(),candidate,"cond",0,note);
}
function sectionAction(k,confirmed){
 let parts=split(k,":"),op=parts[0],id=parts[1],arg=parts[2],c=cursor(),all=secList(c);
 if(op=="sections"||op=="allsec")return sections();
 if(op=="reset"){reset();return sections("Черновик сброшен.");}
 if(op=="save"){saveDraft();return sections("Черновик сохранён на роутере без применения.");}
 if(op=="apply"){
  if(!confirmed)return ask(k,"Применить весь черновик? Возможен краткий перерыв VPN.");
  return sections(applyDraft());
 }
 if(op=="add"){
  if(length(all)>=20)return sections("Лимит редактора — 20 секций.");
  id="section_tg"+seq;
  if(!c.set("forkop",id,"section"))die("add");
  c.set("forkop",id,"label","Section #"+(length(all)+1)+" TG"+seq);
  c.set("forkop",id,"enabled","0");c.set("forkop",id,"action","bypass");
  if(!c.commit("forkop"))die("commit");return sectionAction("edit:"+id);
 }
 let v=filter(all,x=>x[".name"]==id)[0];
 if(!v)return sections("Секция не найдена. Откройте актуальное меню.");
 let pos=index(all,v),a=listOf(v.community_lists),r=[];
 if(op=="route")return routePanel(c,v,arg);
 if(op=="routeadd")return routeInput(c,v,arg,parts[3]);
 if(op=="routeact"&&routeActions[arg]){
  if(!c.set("forkop",id,"action",arg)||!c.commit("forkop"))die("action");
  return sectionAction("edit:"+id);
 }
 if(op=="routedel"&&routeFields[arg]?.kind&&v.action=="connection"){
  let cfg=routeFields[arg],child=parts[3]?c.get_all("forkop",parts[3]):null;
  if(child?.[".type"]!=cfg.kind||child.section!=id)child=null;
  if(!child)return routePanel(c,v,arg);
  if(!confirmed)return ask(k,"Удалить запись «"+cfg.title+"» из черновика секции "+(v.label||id)+"?");
  if(!c.delete("forkop",child[".name"])||!c.commit("forkop"))die("remove route");
  return routePanel(cursor(),v,arg);
 }
 if(op=="edit"||op=="cond"||op=="builtin")return editor(c,v,op,arg);
 if(op=="field")return deviceCondition(arg)?conditionDeviceCard(id,arg):inputCondition(v,arg);
 if(op=="clearfield")return setField(id,arg,"",true);
 if(op=="move"){
  if(pos>0)push(r,[button("↑ Выше","up:"+id)]);
  if(pos+1<length(all))push(r,[button("↓ Ниже","down:"+id)]);
  push(r,[button("К секциям","allsec")]);
  return card("↕ Порядок секций",length(all)>1?"Порядок секции "+(v.label||id):"Секция одна. Добавьте вторую для сортировки.",r);
 }
 if(op=="delete"){
  if(!confirmed)return ask(k,"Убрать "+(v.label||id)+" и её подключения из черновика?");
 let children=filter(items(c,null),x=>x.section==id);
  let groups=map(filter(children,x=>x[".type"]=="fallback_group"),x=>x[".name"]);
  let tunnels=map(filter(children,x=>x[".type"]=="tunnel"),x=>x[".name"]);
  for(let child in filter(items(c,"fallback_level"),x=>index(groups,x.group)>=0))c.delete("forkop",child[".name"]);
  for(let child in filter(items(c,"tunnel_peer"),x=>index(tunnels,x.tunnel)>=0))c.delete("forkop",child[".name"]);
  for(let child in children)c.delete("forkop",child[".name"]);
  c.delete("forkop",id);
 }else if(op=="toggle"||op=="flip"){
  if(v.enabled=="0"&&!hasRules(v))return sections("Сначала выберите списки через «Изменить».");
  c.set("forkop",id,"enabled",v.enabled=="0"?"1":"0");
 }else if(op=="list" && index(lists,arg)>=0){
  if(index(a,arg)>=0)a=filter(a,x=>x!=arg);else{
   let held=conflict(a,arg);
   if(held)return editor(c,v,"builtin",int(index(lists,arg)/10),"Пересечение со списком "+held+". Сначала снимите его.");
   push(a,arg);
  }
  if(!hasRules({...v,community_lists:a})&&(v.enabled!="0"||v.source_ip_cidr))return send("Оставьте хотя бы один список для активной секции.",[[button("Назад","cond:"+id)]]);
  if(length(a))c.set("forkop",id,"community_lists",a);else c.delete("forkop",id,"community_lists");
 }else if(op=="act" && v.action!="connection" && (arg=="block"||arg=="bypass"))c.set("forkop",id,"action",arg);
 else if(op=="up"||op=="down"){
  let dst=pos+(op=="up"?-1:1);
  if(dst>=0&&dst<length(all))c.reorder("forkop",id,all[dst][".index"]);
 }else return sections();
 if(!c.commit("forkop"))die("commit");
 if(op=="list")return sectionAction("builtin:"+id+":"+int(index(lists,arg)/10));
 return op=="flip"||op=="act"?sectionAction("edit:"+id):sections();
}
function logs(level){
 let f=fs.popen("logread | grep -E 'forkop:|sing-box.*(ERROR|FATAL|WARN)' | tail -10","r");
 let lines=split(trim(f.read("all")||""),"\n");f.close();
 let report=[];
 for(let l in lines){
  if(!length(l))continue;
  let tag=match(l,/(ERROR|WARN|FATAL)/i),what="Событие Forkop";
  if(level=="warn"&&uc(tag?.[0]||"")!="WARN")continue;
  if(level=="error"&&index(["ERROR","FATAL"],uc(tag?.[0]||""))<0)continue;
  for(let pair in [["no fakeip record","Нет записи FakeIP"],["network is unreachable","Сеть недоступна"],["missing default interface","Нет основного интерфейса"],["missing supported outbound","Нет доступного узла"],["context deadline exceeded","Истекло время ожидания"],["connection refused","Подключение отклонено"],["dns:","Ошибка DNS"],["Starting Forkop","Запуск"],["Forkop started","Служба запущена"],["Forkop stopped","Служба остановлена"],["Configuration applied","Настройки применены"],["rule-set subnets","Подсети загружены"],["Reloading sing-box","Обновление ядра"]]){
   if(index(l,pair[0])>=0){what=pair[1];break;}
  }
  let title=(tag?(tag[0]=="WARN"?"🟠 ":"🔴 "):"🔹 ")+what;
  let last=report[-1],stamp=substr(l,11,8);
  if(last && last.title==title){last.n++;last.stamp=stamp;}
  else push(report,{title,stamp,n:1});
 }
 let result=[];
 for(let e in report)unshift(result,e.title+(e.n>1?"  ×"+e.n:"")+"\n"+e.stamp);
 return "Последние события · без адресов и ключей\n\n"+(join("\n\n",result)||"Нет записей");
}
unshift(REQUIRE_SEARCH_PATH,"/usr/lib/forkop/*.uc");
let clash=require("singbox.clash_api");
function encode(t){
 let r="";
 for(let i=0;i<length(t);i++){
  let c=substr(t,i,1);
  r+=match(c,/^[a-zA-Z0-9._-]$/)?c:sprintf("%%%02X",ord(t,i));
 }
 return r;
}
function latencyQuery(timeout){
 let c=uci.cursor(),url=c.get("forkop","settings","latency_test_url");
 if(!url||!match(url,/^https?:\/\/[^[:space:]<>]+$/i)||length(url)>440)url="https://www.gstatic.com/generate_204";
 return "?url="+encode(url)+"&timeout="+timeout;
}
function latency(tag,timeout){
 try{
  let a=clash.request("GET","/proxies/"+encode(tag)+"/delay"+latencyQuery(timeout||6000),"");
  return parse(a.body)?.delay||0;
 }catch(e){return 0;}
}
let refreshAll;
let nodePicker=null, dashboardProbe={};
function dashboardSections(){
 let c=uci.cursor();
 c.load("forkop");
 return filter(secList(c),v=>v.enabled!="0"&&v.action=="connection");
}
function dashSize(n){
 if(n==null)return "—";
 if(n>=1000000000)return sprintf("%.2f ГБ",n/1000000000);
 if(n>=1000000)return sprintf("%.1f МБ",n/1000000);
 if(n>=1000)return sprintf("%.1f КБ",n/1000);
 return sprintf("%d Б",n);
}
function dashAge(seconds){
 if(seconds==null)return "—";
 if(seconds>=86400)return sprintf("%d д %d ч",seconds/86400,(seconds%86400)/3600);
 if(seconds>=3600)return sprintf("%d ч %d мин",seconds/3600,(seconds%3600)/60);
 if(seconds>=60)return sprintf("%d мин",seconds/60);
 return sprintf("%d с",seconds);
}
function dashboardSample(){
 let summary=function(){return parse(cmd("forkop clash_summary")?.body);};
 let usage=function(){return cmd("ubus call forkop usage");};
 let first=summary(),a=usage();
 if(mode=="run")system("sleep 1");
 let last=summary(),b=usage();
 let same=a?.running&&b?.running&&a.started==b.started;
 let dt=same?(b.clock_ms-a.clock_ms)/1000:0;
 let rate=function(key){
  return dt>0&&first&&last&&last[key]>=first[key]?dashSize((last[key]-first[key])/dt)+"/с":"—";
 };
 let cpu=dt>0&&b.cpu_ticks>=a.cpu_ticks?sprintf("%.1f%%",(b.cpu_ticks-a.cpu_ticks)/dt/max(1,b.cpus)):"—";
 return [
  "Трафик\nИсходящий: "+rate("uploadTotal")+"\nВходящий: "+rate("downloadTotal"),
  "Всего трафика\nИсходящий: "+dashSize(last?.uploadTotal)+"\nВходящий: "+dashSize(last?.downloadTotal),
  "Нагрузка\nПроцессор: "+cpu+"\nПамять: "+dashSize(b?.running?b.memory_kb*1024:null),
  "Ядро\nСоединения: "+(last?.connections??"—")+"\nРаботает: "+dashAge(b?.running?max(0,int(b.clock_ms/1000-b.started/100)):null)
 ];
}
function dashboardDelay(p,g,tag){
 let cache=dashboardProbe[g];
 return cache&&time()-cache.at<180&&cache.delays[tag]!=null?cache.delays[tag]:p?.[tag]?.history?.[-1]?.delay||0;
}
function providerCard(provider,sub,rows,lines){
 let meta=provider.subscriptionMetadata||{},info=provider.subscriptionInfo||{};
 let title=meta.title||meta.fileName;
 push(lines,"\n"+label(sub.tag||sub[".name"],40)+(title?" · "+label(title,60):""));
 if(info.Expire>0){
  let d=localtime(info.Expire);
  push(lines,sprintf("Истекает %02d.%02d.%04d",d.mday,d.mon,d.year));
 }
 if(info.Total>0||info.Upload||info.Download)push(lines,"Трафик подписки: "+dashSize((info.Upload||0)+(info.Download||0))+" / "+(info.Total?dashSize(info.Total):"∞"));
 let updated=match(provider.updatedAt||"",/^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?Z$/);
 if(updated){
  let timestamp=timegm({year:int(updated[1]),mon:int(updated[2]),mday:int(updated[3]),hour:int(updated[4]),min:int(updated[5]),sec:int(updated[6])});
  if(timestamp>0&&timestamp<=time())push(lines,"Обновлена "+dashAge(time()-timestamp)+" назад");
 }
 if(meta.announce)push(lines,label(meta.announce,210));
 let links=[];
 for(let pair in [["Профиль",meta.webPageUrl],["Поддержка",meta.supportUrl],["Подробнее",meta.announceUrl]]){
  let url=pair[1];
  if(url&&match(url,/^https:\/\/[a-zA-Z0-9.-]+(\/[^[:space:]<>]*)?$/))push(links,{text:pair[0],url});
 }
 if(length(links))push(rows,links);
}
let dashboardFollow=null;
function panel(note,page){
 let p=proxies(),sections=dashboardSections(),pos=int(page||0);
 if(pos<0||pos>=length(sections))pos=0;
 let rows=[[button("Обновить подписки","subupdate"),button("Обновить списки","rulesupdate")],
  [button("Проверить все секции","dall"),button("Tailscale","dtails")]];
 let lines=dashboardSample();
 if(note)unshift(lines,note);
 let route=sections[pos];
 if(route){
  let id=route[".name"],g=route.label||id,selected=p?.[g]?.now;
  let delay=dashboardDelay(p,g,selected);
  push(lines,g+"  ·  "+(selected?label(node(selected),45):"нет активного узла")+(delay?"  ·  "+delay+" мс":""));
  push(rows,[button("Узлы","page:"+id+":0:0"),button("Задержка","probe:"+id),button("IP выхода","exit:"+id)]);
  push(rows,[button("URLTest и Fallback","dglist:"+id)]);
  let c=uci.cursor(),providers=parse(cmd("forkop clash_api GET /providers/proxies")?.body)?.providers;
  c.load("forkop");
  for(let sub in slice(filter(items(c,"subscription_url"),v=>v.section==id&&v.show_dashboard_metadata!="0"),0,3)){
   let provider=providers?.[g+"/"+sub.tag];
   if(provider)providerCard(provider,sub,rows,lines);
  }
  let nav=[];
  if(pos>0)push(nav,button("‹ Секция","dash:"+(pos-1)));
  if(pos+1<length(sections))push(nav,button("Секция ›","dash:"+(pos+1)));
  if(length(nav))push(rows,nav);
 }else push(lines,"Нет активных секций подключения.");
 let following=!!(mid&&dashboardFollow?.mid==mid);
 if(following)dashboardFollow.page=pos;
 push(rows,[button("↻ Обновить данные","dash:"+pos),
  button(following?"Остановить автообновление":"Автообновление","dfollow:"+pos)],back());
 return card("📊 Дашборд",join("\n\n",lines),rows);
}
function toggleDashboardFollow(page){
 if(!mid)return panel(null,page);
 dashboardFollow=dashboardFollow?.mid==mid?null:{mid,page,next:time()+8,until:time()+300};
 let result=panel(null,page);
 if(dashboardFollow&&result?.result?.message_id)dashboardFollow.mid=result.result.message_id;
 if(!result?.ok&&index(result?.description||"","message is not modified")<0)dashboardFollow=null;
 return result;
}
function refreshDashboard(){
 let follow=dashboardFollow,now=time();
 if(!follow||now<follow.next)return;
 let oldMid=mid;mid=follow.mid;backgroundEdit=true;
 if(now>=follow.until)dashboardFollow=null;
 try{
  let sent=panel(dashboardFollow?null:"Автообновление завершено.",follow.page);
  if(!sent?.ok&&index(sent?.description||"","message is not modified")<0)dashboardFollow=null;
 }catch(e){dashboardFollow=null;}
 backgroundEdit=false;mid=oldMid;
 if(dashboardFollow)dashboardFollow.next=time()+8;
}
function dashboardCheck(id,action){
 let sections=dashboardSections(),route=filter(sections,v=>v[".name"]==id)[0];
 if(!route)return panel("Секция недоступна.");
 let g=route.label||id,p=proxies(),selected=p?.[g]?.now;
 if(!selected)return panel("Нет активного узла.",index(sections,route));
 let heading=action=="exit"?"IP выхода":"Проверка задержки";
 let lines=[g];
 try{
  if(action=="exit"){
   let answer=clash.request("GET","/proxies/"+encode(g)+"/exit?timeout=5000","");
   let ip=parse(answer?.body);
   for(let version in ["ipv4","ipv6"]){
    let a=ip?.[version];
    push(lines,(version=="ipv4"?"IPv4":"IPv6")+": "+(a?.address?label(a.address,50)+(a.country?" · "+label(a.country,40):""):"нет ответа"));
   }
  }else{
   let answer=clash.request("GET","/group/"+encode(g)+"/delay"+latencyQuery(6000),"");
   let delays=parse(answer?.body);
   if(answer?.status!=200||type(delays)!="object")die("delay");
   dashboardProbe[g]={at:time(),delays};
   let tags=p[g].all||[],count=length(filter(tags,v=>delays[v]>0));
   push(lines,"Ответили: "+count+" из "+length(tags));
   if(delays[selected])push(lines,"Выбранный узел: "+delays[selected]+" мс");
  }
 }catch(e){push(lines,"Ядро не вернуло результат.");}
 return card(heading,join("\n",lines),[[button("Узлы","page:"+id+":0:1"),button("Проверить снова",action+":"+id)],[button("Дашборд","dash:"+index(sections,route))],back()]);
}
function serverPage(k){
 let parts=split(k,":"),id=parts[1],p=proxies();
 if(parts[0]=="pick"){
  let tag=nodePicker?.seq==id&&time()<nodePicker.until?nodePicker.tags[int(parts[2])]:null;
  if(!tag)return panel("Список узлов устарел. Откройте его заново.");
  let g=nodePicker.group,prev=p?.[g]?.now;
  if(!prev||index(p[g].all||[],tag)<0)return panel("Список узлов изменился.");
  return ask({group:g,tag,previous:prev},"Выбрать "+node(tag)+"? Текущие соединения могут прерваться.");
 }
 let sections=dashboardSections(),route=filter(sections,v=>v[".name"]==id)[0];
 if(!route)return panel("Секция недоступна.");
 let g=route.label||id,a=slice(p?.[g]?.all||[],0),i=int(parts[2]||0),sorted=parts[3]=="1",rows=[],nav=[];
 if(!length(a))return panel("Узлы недоступны.",index(sections,route));
 if(i<0||i>=length(a))i=0;
 if(sorted)sort(a,(x,y)=>(dashboardDelay(p,g,x)||999999)-(dashboardDelay(p,g,y)||999999));
 nodePicker={seq:""+seq,until:time()+180,group:g,tags:slice(a,i,i+8),back:"page:"+id+":"+i+":"+(sorted?"1":"0")};
 for(let j=0;j<length(nodePicker.tags);j++){
  let tag=nodePicker.tags[j],delay=dashboardDelay(p,g,tag);
  push(rows,[button((tag==p[g].now?"✓ ":"")+(i+j+1)+". "+label(node(tag),36)+(delay?" · "+delay+" мс":""),"dnode:"+seq+":"+j)]);
 }
 let prefix="page:"+id+":",suffix=sorted?":1":":0";
 if(i>0)push(nav,button("‹ Назад",prefix+(i-8)+suffix));
 if(i+8<length(a))push(nav,button("Далее ›",prefix+(i+8)+suffix));
 if(length(nav))push(rows,nav);
 push(rows,[button(sorted?"Порядок Forkop":"Сортировать по задержке",prefix+"0:"+(sorted?"0":"1"))],[button("Дашборд","dash:"+index(sections,route))],back());
 return card("Узлы · "+g,"Выбрано: "+node(p[g].now)+"\nСтраница "+(int(i/8)+1)+" из "+int((length(a)+7)/8),rows);
}
function switchTo(groupName,tag){
 let answer=clash.request("PUT","/proxies/"+encode(groupName),sprintf("%J",{name:tag}));
 return answer.status>=200&&answer.status<300;
}
function perform(action){
 if(mode!="run")return;
 if(action.subscription)return applySubscription(action);
 if(action.refresh){
  if(action.refresh=="subupdate")return refreshAll();
  let answer=clash.request("PUT","/providers/rules","");
  return panel(answer.status>=200&&answer.status<300?"Forkop принял обновление списков.":"Обновление списков завершилось ошибкой.");
 }
 let g=action.group,prev=action.previous,p=proxies();
 if(!g||p?.[g]?.now!=prev||index(p[g].all||[],action.tag)<0)return panel("Выбор изменился. Откройте список заново.");
 if(prev==action.tag)return panel("Этот узел уже выбран.");
 if(!latency(action.tag))return panel("Узел не ответил на проверку.");
 try{
  if(switchTo(g,action.tag)&&proxies()?.[g]?.now==action.tag&&api("getMe",{})?.ok)return panel("Выбран "+node(action.tag));
 }catch(e){}
 let ok=switchTo(g,prev)&&proxies()?.[g]?.now==prev;
 return panel(ok?"Связь не подтверждена. Предыдущий выбор восстановлен.":"Проверьте выбор узла в LuCI.");
}
function view(k){
 if(match(k,/^(page|pick):/))return serverPage(k);
 if(match(k,/^(probe|exit):/)){
  let parts=split(k,":");
  return dashboardCheck(parts[1],parts[0]);
 }
 if(match(k,/^dash:[0-9]+$/))return panel("",int(split(k,":")[1]));
 if(k=="subupdate"||k=="rulesupdate")return ask({refresh:k},k=="subupdate"?"Обновить все подписки?":"Обновить списки маршрутизации?");
 if(k=="review"){
  let c=cursor(),lines=[];
  for(let v in secList(c))push(lines,(v.label||v[".name"])+" · "+actionName(v.action)+" · "+(v.enabled=="0"?"выкл":"вкл")+"\n"+join(", ",listOf(v.community_lists)));
  return card("🗂 Черновик",join("\n\n",lines)||"Секций нет.",[[button("Сохранить и применить","apply")],[button("К секциям","allsec")],back()]);
 }
 if(k=="settings"){
  let c=uci.cursor(),v=c.get_all("forkop","settings");
  return card("⚙️ Настройки","DNS: "+join(", ",listOf(v.dns_server))+"\nОпрос DNS: "+(v.dns_main_fallback_strategy=="sequential"?"по очереди":"параллельно")+"\nКонтроль WAN: "+(v.enable_badwan_interface_monitoring=="1"?"вкл":"выкл")+"\nУведомления: "+(fs.stat(dir+"alerts")?"вкл":"выкл")+"\nОбновление списков: "+(v.update_interval=="1d"?"раз в сутки":v.update_interval),[[button("Уведомления","alerts"),button("Проверить DNS","dns")],[button("🔑 Подписки","subs")],[button("Перезапустить Forkop","restart")],[button("⏻ Перезагрузить роутер","router")],back()]);
 }
 if(k=="vpn"){
  let s=cmd("forkop check_servers");
  return card("🌐 VPN-сервер",(!s?"Нет данных о серверах.":length(s.items||[])?"Входящих серверов: "+length(s.items):"Входящие серверы не настроены.")+"\n\nДля исходящего VPN выберите узел из подписки.",[[button("Выбор узла","page:0"),button("Дашборд","dashboard")],[button("↻ Проверить снова","vpn")],back()]);
 }
 if(k=="components"){
  let s=cmd("forkop check_service"),p=fs.popen("forkop show_version","r"),v=trim(p.read("all"));p.close();
  return card("🧩 Компоненты","Forkop  ·  "+v+"\nsing-box "+(s?.core?.version||"нет данных")+" · "+(s?.core?.variant||"—")+"\nКонфликты: "+length(s?.conflicts||[]),[[button("Обновить сведения","components")],back()]);
 }
 if(k=="status")return card("📡 Статус",status(),[[button("DNS","dns"),button("Маршрутизация","routes")],[button("↻ Обновить","status"),button("Перезапуск","restart")],back()]);
 if(k=="monitor")return card("📈 Мониторинг",traffic()+"\n\n"+nodes(),[[button("Обновить","monitor"),button("Уведомления","alerts")],back()]);
 if(k=="dashboard")return panel("");
 if(k=="logs")return card("📋 Логи",logs(),[[button("Обновить","logs")],back()]);
 return sectionAction(k,false);
}
let awaiting=null, ticket=dir+"reboot.json";
function subscriptions(note){
 let c=cursor(),rows=[[button("＋ Добавить подписку","subadd")]];
 let lines=[note||"Выберите подписку для замены ключа."];
 let active=parse(cmd("forkop clash_api GET /providers/proxies")?.body)?.providers;
 for(let v in items(c,"subscription_url")){
  if(substr(v.url||"",0,8)!="https://")continue;
  let tag=v.tag||v[".name"],name=c.get("forkop",v.section,"label")||v.section;
  let current=active?.[name+"/"+tag];
  push(lines,"\n"+label(tag)+"  ·  "+label(name)+(current?"\nУзлов: "+length(current.proxies||[]):"\nНет данных о загрузке"));
  push(rows,[button("Заменить ключ · "+label(tag),"subkey:"+v[".name"])]);
 }
 push(rows,[button("Обновить подписки","subsync")],[button("‹ Дашборд","dashboard")],back());
 return card("🔑 Подписки",join("\n",lines),rows);
}
let subscriptionTargets=null, inputLink;
function subscriptionSections(c){
 return filter(secList(c),v=>v.action=="connection"&&v.enabled!="0");
}
function subscriptionTargetPage(token,page){
 let c=cursor(),targets=subscriptionSections(c),offset=int(page||0)*8;
 if(token&&(!subscriptionTargets||subscriptionTargets.token!=token||
    subscriptionTargets.until<time()||subscriptionTargets.config!=fs.readfile(draft)))
  return subscriptions("Список секций изменился. Откройте его заново.");
 if(!length(targets))return subscriptions("Включите секцию подключения перед добавлением подписки.");
 if(length(targets)==1)return inputLink(null,targets[0][".name"]);
 if(offset<0||offset>=length(targets))offset=0;
 let key=""+seq;
 subscriptionTargets={token:key,until:time()+180,config:fs.readfile(draft),ids:map(targets,v=>v[".name"])};
 let rows=[],nav=[];
 for(let i=offset;i<min(length(targets),offset+8);i++)
  push(rows,[button(label(targets[i].label||targets[i][".name"],40),"subpick:"+key+":"+i)]);
 if(offset>0)push(nav,button("‹ Назад","subpage:"+key+":"+(offset/8-1)));
 if(offset+8<length(targets))push(nav,button("Далее ›","subpage:"+key+":"+(offset/8+1)));
 if(length(nav))push(rows,nav);
 push(rows,[button("Отмена","subs")]);
 return card("Добавить подписку","Выберите секцию подключения.",rows);
}
function pickSubscriptionTarget(token,indexText){
 let snapshot=subscriptionTargets;
 subscriptionTargets=null;
 let id=snapshot?.ids?.[int(indexText)];
 if(!snapshot||snapshot.token!=token||snapshot.until<time()||!id||
    snapshot.config!=fs.readfile(draft))
  return subscriptions("Список секций изменился. Откройте его заново.");
 return inputLink(null,id);
}
inputLink=function(id,targetId){
 let c=cursor(),sub=id?c.get_all("forkop",id):null;
 if(id&&sub?.[".type"]!="subscription_url")return subscriptions("Подписка не найдена.");
 if(fs.readfile(live)!=fs.readfile(base)||fs.readfile(base)!=fs.readfile(draft))
  return sections("Сначала примените или сбросьте черновик секций.");
 let selected=id?sub.section:targetId;
 let target=filter(subscriptionSections(c),v=>v[".name"]==selected)[0];
 if(!target)return subscriptions("Выбранная секция подключения отсутствует или отключена.");
 targetId=target[".name"];
 awaiting={id,target:targetId,until:time()+180};
 return card(id?"🔑 Заменить ключ":"🔑 Добавить подписку",
  (id?"Замена для "+label(sub.tag):"Новая подписка в "+label(target.label||targetId))+
  "\n\nПришлите полную ссылку https:// отдельным сообщением в течение 3 минут.\n\nСсылка пройдёт через Telegram. Бот попробует удалить её из чата. До подтверждения ничего не изменится.",
  [[button("Отмена","subs")]]);
};
function hostOf(url){
 if(length(url)>2048||match(url,/[[:space:][:cntrl:]<>"'\\]/))return null;
 let m=match(url,/^https:\/\/([a-zA-Z0-9.-]+)(:[0-9]{1,5})?\/[^#]+(#.*)?$/);
 if(!m||length(m[1])>253)return null;
 let host=lc(m[1]);
 if(!match(host,/^[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,63}$/)||match(host,/\.(local|lan|internal|localhost|home|invalid)$/))return null;
 if(m[2]&&(int(substr(m[2],1))<1||int(substr(m[2],1))>65535))return null;
 return host;
}
function acceptLink(m){
 let inProgress=awaiting;awaiting=null;
 let url=trim(m.text||""),host=hostOf(url);
 if((mode!="run"&&mode!="test")||!match(url,/^https?:\/\//i))return subscriptions("Нужна полная HTTPS-ссылка. Повторите ввод через кнопку.");
 let removed=mode=="test"||api("deleteMessage",{chat_id:owner,message_id:m.message_id})?.ok;
 if(!removed)return subscriptions("Не удалось удалить сообщение. Удалите его вручную. Ключ не сохранён.");
 if(!inProgress||time()>inProgress.until)return subscriptions("Время ввода истекло. Начните заново.");
 if(!host)return subscriptions("Нужна полная HTTPS-ссылка подписки с доменным именем.");
 let c=cursor(),subs=items(c,"subscription_url");
 for(let v in subs)if(v.url==url)return subscriptions("Эта ссылка уже добавлена.");
 let tag=inProgress.id?c.get("forkop",inProgress.id,"tag"):"tg"+seq;
 if(!tag)return subscriptions("Запись изменилась. Откройте список заново.");
 return ask({subscription:true,id:inProgress.id,target:inProgress.target,tag,url},
  (inProgress.id?"Заменить ключ "+label(tag):"Добавить "+tag)+"?\nСервер: "+host+
  "\n\nForkop загрузит узлы с этого сервера и передаст провайдеру стандартные заголовки устройства. Возможен короткий перерыв VPN.");
}
function localSubscriptionPath(value){
 if(length(value||"")>500||!match(value||"",/^\/[-a-zA-Z0-9_\/.]+$/)||match(value,/(^|\/)\.\.?($|\/)/))return false;
 let stat=fs.stat(value);
 return stat?.type=="file"&&stat.size>0;
}
function setSubscription(c,a){
 let id=a.id||("sub_tg"+seq);
 let remote=!!hostOf(a.url);
 if(!remote&&!localSubscriptionPath(a.url))return false;
 if(a.id){
  if(c.get("forkop",id)!="subscription_url"||c.get("forkop",id,"tag")!=a.tag)return false;
  if(remote&&hostOf(c.get("forkop",id,"url")||"")!=hostOf(a.url)&&!c.set("forkop",id,"header",require("singbox.subscription_headers").default_header_lines()))
   return false;
 }else{
  if(c.get("forkop",id)||!c.set("forkop",id,"subscription_url"))return false;
  let opts={section:a.target,tag:a.tag,server_filter_mode:"all"};
  if(remote)opts={...opts,subscription_update_enabled:"1",subscription_update_interval:"1h",download_via_proxy_enabled:"0",
   show_dashboard_metadata:"1",header:require("singbox.subscription_headers").default_header_lines()};
  for(let key,val in opts)if(!c.set("forkop",id,key,val))return false;
 }
 return c.set("forkop",id,"url",a.url)&&c.commit("forkop");
}
applySubscription=function(a){
 if(mode!="run")return;
 let c=cursor(),orig=fs.readfile(live),name=c.get("forkop",a.target,"label");
 if(!name||orig!=fs.readfile(base)||orig!=fs.readfile(draft)||system("test -z \"$(uci changes forkop)\"")!=0)
  return subscriptions("Настройки изменились. Проверьте раздел «Секции».");
 let ok=false;
 try{
  if(!setSubscription(c,a))die("draft");
  let raw=fs.readfile(draft);
  if(!raw||raw==orig||orig!=fs.readfile(live))die("conflict");
  write(dir+"before-subscription",orig);
  write(live,raw);
  if(system("/etc/init.d/forkop reload on_config_change >/dev/null 2>&1")!=0)die("reload");
  let path="/providers/proxies/"+encode(name+"/"+a.tag);
  {
   let r=clash.request("PUT",path,"");
   if(r.status<200||r.status>=300)die("update");
  }
  for(let i=0;i<5;i++){
   let p=parse(cmd("forkop clash_api GET /providers/proxies")?.body)?.providers;
   if(length(p?.[name+"/"+a.tag]?.proxies||[])&&cmd("forkop get_status")?.running&&proxies()?.[name]?.now){
    ok=!!api("getMe",{})?.ok;
    if(ok)break;
   }
   system("sleep 2");
  }
 }catch(e){}
 let restored=false;
 if(!ok&&fs.readfile(live)==fs.readfile(draft)&&fs.readfile(live)!=orig){
  write(live,orig);
  restored=system("/etc/init.d/forkop reload on_config_change >/dev/null 2>&1")==0&&cmd("forkop get_status")?.running;
  if(a.id&&restored)try{clash.request("PUT","/providers/proxies/"+encode(name+"/"+a.tag),"");}catch(e){}
 }
 system("chmod 600 /etc/sing-box/config.json /etc/config/forkop");
 fs.unlink(draft);fs.unlink(base);
 if(ok){fs.unlink(saved);fs.unlink(saved+".base");}
 return subscriptions(ok?"Подписка проверена и применена.":restored?"Проверка не прошла. Прежние настройки восстановлены.":"Не удалось применить подписку. Проверьте состояние Forkop.");
};
function rebootRouter(){
 if(mode!="run"||!mid)return;
 let boot=trim(fs.readfile("/proc/sys/kernel/random/boot_id")||"");
 if(!boot||system("test -z \"$(uci changes)\"")!=0)
  return card("Перезагрузка отменена","Проверьте несохранённые изменения в LuCI.",[back()]);
 if(fs.stat(draft)&&fs.readfile(draft)!=fs.readfile(base)){
  if(fs.readfile(base)!=fs.readfile(live))
   return card("Перезагрузка отменена","Настройки Forkop изменились вне бота. Проверьте черновик перед перезагрузкой.",[[button("Секции","sections"),button("Статус","status")],back()]);
  saveDraft();
 }
 let res=card("⏳ Перезагрузка","Роутер уходит на перезагрузку. После запуска бот обновит это сообщение.",[]);
 if(!res?.ok)return;
 mid=res.result?.message_id||mid;
 write(ticket,sprintf("%J",{boot,mid,seq}));
 if(!api("getUpdates",{offset,timeout:0,limit:1})?.ok){fs.unlink(ticket);return card("Перезагрузка отменена","Нет подтверждения от Telegram.",[back()]);}
 system("sync");
 if(system("ubus call system reboot >/dev/null 2>&1")!=0){
  fs.unlink(ticket);return card("Перезагрузка","Роутер не принял команду.",[back()]);
 }
 system("sleep 20");
}
function reportBoot(){
 if(!fs.stat(ticket))return;
 let t=parse(fs.readfile(ticket)),boot=trim(fs.readfile("/proc/sys/kernel/random/boot_id")||"");
 if(!t?.mid||!boot||boot==t.boot)return;
 mid=t.mid;
 let reply=card("Перезагрузка завершена",status(),[[button("Проверить статус","status")],back()]);
 mid=null;
 if(reply?.ok)fs.unlink(ticket);
}

function routerPanel(confirm){
 if(!confirm)return card("⏻ Перезагрузка роутера","Интернет, VPN и сервисы роутера временно отключатся.",[[button("Перезагрузить роутер","rebootAsk")],back()]);
 if(!mid)return home();
 pending={code:"yes"+seq,until:time()+30,action:{reboot:true},message:mid};
 let result=card("⚠️ Перезагрузить роутер?","На время перезагрузки отключатся интернет, VPN и сервисы роутера. Подтверждение действует 30 секунд.",[
  [button("Да, перезагрузить роутер",pending.code,"danger")],[button("Отмена · к статусу","status")]]);
 if(!result?.ok)pending=null;
 else if(result.result?.message_id)pending.message=result.result.message_id;
 return result;
}
refreshAll=function(){
 let c=uci.cursor(),total=0,ok=0;
 c.load("forkop");
 for(let sub in items(c,"subscription_url")){
  let name=c.get("forkop",sub.section,"label");
  if(!name||!sub.tag)continue;
  total++;
  try{
   let r=clash.request("PUT","/providers/proxies/"+encode(name+"/"+sub.tag),"");
   if(r.status>=200&&r.status<300)ok++;
  }catch(e){}
 }
 return panel("Forkop принял обновление подписок: "+ok+" из "+total+".");
};

routeFields={
 name:{title:"Имя секции"},
 uri:{title:"URI подключения",kind:"connection_link",option:"uri"},
 sub:{title:"Подписка",kind:"subscription_url",option:"url"},
 net:{title:"Сетевой интерфейс",kind:"section_interface",option:"name"}
};
routeActions={connection:"Connection",bypass:"Bypass",block:"Block",dns:"DNS"};
function netNames(){
 let names=[];
 require("uci").cursor().foreach("network","interface",v=>push(names,v[".name"]));
 return names;
}
routePanel=function(c,v,field){
 let id=v[".name"],cfg=routeFields[field];
 if(field=="action"){
  let rows=[];
  for(let key,val in routeActions)push(rows,[button((v.action==key?"✓ ":"")+val,"routeact:"+id+":"+key)]);
  push(rows,[button("‹ Маршрут","edit:"+id)]);
  return card("Действие","Выберите действие при совпадении условий секции.",rows);
 }
 if(!cfg)return editor(c,v,"edit");
 if(field=="name"){
  editing={id,routeField:field,until:time()+180};
  return card(cfg.title,"Текущее имя: "+(v.label||id)+"\n\nПришлите новое имя одним сообщением.",[[button("Отмена","edit:"+id)]]);
 }
 if(v.action!="connection")return editor(c,v,"edit");
 let children=filter(items(c,cfg.kind),x=>x.section==id);
 let rows=[[button("＋ Добавить","routeadd:"+id+":"+field)]],lines=[];
 for(let child in slice(children,0,20)){
  let i=index(children,child),ref=id+":"+field+":"+child[".name"];
  let name=child.tag||child.display_name||child.name||(cfg.title+" "+(i+1));
  push(lines,label(name)+(field=="sub"?(substr(child.url||"",0,1)=="/"?" · файл":" · URL"):""));
  push(rows,[button("Изменить "+label(name),"routeadd:"+ref),button("Удалить","routedel:"+ref)]);
  if(field=="sub"||field=="net")push(rows,[button("Настройки "+label(name),"childcfg:"+child[".name"])]);
  if(field=="uri")push(rows,[button("Подключать через секцию","cascade:"+child[".name"])]);
 }
 push(rows,[button("‹ Маршрут","edit:"+id)]);
 return card(cfg.title,join("\n",lines)||"Пока ничего не добавлено.",rows);
};
routeInput=function(c,v,field,childId){
 let cfg=routeFields[field],id=v[".name"];
 if(!cfg?.kind||v.action!="connection")return editor(c,v,"edit");
 let child=childId?c.get_all("forkop",childId):null;
 if(childId&&(child?.[".type"]!=cfg.kind||child.section!=id))return routePanel(c,v,field);
 editing={id,routeField:field,child:child?.[".name"],until:time()+180};
 let text=field=="net"?"Пришлите имя интерфейса.\nДоступны: "+join(", ",netNames()):
  field=="sub"?"Пришлите полную ссылку HTTPS или абсолютный путь к существующему файлу на роутере, например /etc/subscriptions/provider.txt.":"Пришлите URI подключения.";
 if(field!="net")text+="\n\nБот попробует удалить сообщение с данными после получения.";
 return card(cfg.title,text,[[button("Отмена","route:"+id+":"+field)]]);
};
function saveRoute(input,message){
 let c=cursor(),id=input.id,field=input.routeField,cfg=routeFields[field];
 let v=c.get_all("forkop",id),value=trim(message.text||"");
 if(v?.[".type"]!="section"||!cfg)return sections();
 let fail=function(note){return editor(c,v,"edit",0,note);};
 if(field=="name"){
  if(!length(value)||length(value)>64||match(value,/[[:cntrl:]\/]/)||length(filter(secList(c),x=>x[".name"]!=id&&x.label==value)))
   return fail("Укажите уникальное имя длиной до 64 байт, без косой черты.");
  if(!c.set("forkop",id,"label",value)||!c.commit("forkop"))die("name");
  return editor(cursor(),cursor().get_all("forkop",id),"edit",0,"Имя изменено в черновике.");
 }
 if(v.action!="connection")return fail("Для этого поля нужно действие Connection.");
 if(field=="sub"||field=="uri"){
  if(mode=="run"&&!api("deleteMessage",{chat_id:owner,message_id:message.message_id})?.ok)
   return fail("Telegram не удалил сообщение. Удалите его вручную. Поле не изменено.");
 }
 if(field=="sub"&&!hostOf(value)&&!localSubscriptionPath(value))
  return fail("Нужна ссылка HTTPS или абсолютный путь к существующему непустому файлу на роутере.");
 if(field=="net"&&index(netNames(),value)<0)return fail("Интерфейс с таким именем не найден.");
 if(field=="uri"){
  let scheme=match(value,/^([a-z0-9+]+):\/\/.+$/i),types=require("singbox.constants").LINK_SCHEME_OUTBOUND_TYPES;
  if(length(value)>3000||match(value,/[[:space:][:cntrl:]]/)||!types[lc(scheme?.[1]||"")])
   return fail("Проверьте URI и протокол подключения.");
 }
 let siblings=filter(items(c,cfg.kind),x=>x.section==id);
 if(length(filter(siblings,x=>x[".name"]!=input.child&&x[cfg.option]==value)))return fail("Такое значение уже добавлено.");
 let child=input.child||("rt_"+seq);
 let current=input.child?c.get_all("forkop",child):null;
 if(input.child&&(current?.[".type"]!=cfg.kind||current.section!=id))return fail("Запись изменилась. Откройте её снова.");
 if(field=="sub"){
  if(!setSubscription(c,{id:input.child,target:id,tag:current?.tag||("tg"+seq),url:value}))return fail("Не удалось сохранить подписку в черновик.");
 }else{
  if(!input.child){
   if(c.get("forkop",child)||!c.set("forkop",child,cfg.kind)||!c.set("forkop",child,"section",id))die("create");
   if(field=="uri")c.set("forkop",child,"name","URI "+seq);
  }
  if(field=="net"&&!input.child&&(!c.set("forkop",child,"display_name",value)||!c.set("forkop",child,"domain_resolver_enabled","0")))die("network");
  if(!c.set("forkop",child,cfg.option,value)||!c.commit("forkop"))die("route");
 }
 return editor(cursor(),v,"edit",0,"Поле изменено в черновике.");
}

function serverRandom(bytes){
 let f=fs.open("/dev/urandom","r"),raw=f?.read(bytes);
 f?.close();
 if(length(raw||"")!=bytes)die("random");
 return raw;
}
function randomHex(bytes){
 let raw=serverRandom(bytes),value="";
 for(let i=0;i<bytes;i++)value+=sprintf("%02x",ord(raw,i));
 return value;
}
let configFields={
 dns_server:{group:"dns",label:"DNS-серверы",kind:"dns"},
 bootstrap_dns_server:{group:"dns",label:"Bootstrap DNS",kind:"dns"},
 dns_main_fallback_strategy:{group:"dns",label:"Режим опроса DNS",choices:["sequential","parallel"]},
 dns_bootstrap_fallback_strategy:{group:"dns",label:"Режим Bootstrap DNS",choices:["sequential","parallel"]},
 dns_strategy:{group:"dns",label:"Стратегия IPv4 / IPv6",choices:["prefer_ipv4","ipv4_only","prefer_ipv6","ipv6_only"]},
 dns_timeout:{group:"dns",label:"Тайм-аут DNS",kind:"duration"},
 dns_rewrite_ttl:{group:"dns",label:"TTL ответа DNS",kind:"integer"},
 unmatched_dns_mode:{group:"dns",label:"DNS вне правил",choices:["forkop","router"]},
 source_network_interfaces:{group:"net",label:"Входящие интерфейсы",kind:"devices"},
 enable_output_network_interface:{group:"net",label:"Привязка исходящего интерфейса",choices:["1","0"]},
 output_network_interface:{group:"net",label:"Исходящий интерфейс",kind:"device"},
 enable_badwan_interface_monitoring:{group:"net",label:"Контроль WAN",choices:["1","0"]},
 badwan_monitored_interfaces:{group:"net",label:"Контролируемые WAN-интерфейсы",kind:"interfaces"},
 badwan_reload_delay:{group:"net",label:"Задержка при смене WAN, мс",kind:"integer"},
 disable_quic:{group:"traffic",label:"Блокировать QUIC",choices:["1","0"]},
 bittorrent_direct:{group:"traffic",label:"BitTorrent напрямую",choices:["1","0"]},
 unified_delay:{group:"traffic",label:"Единый замер задержки",choices:["1","0"]},
 list_update_enabled:{group:"updates",label:"Автообновление списков",choices:["1","0"]},
 update_interval:{group:"updates",label:"Интервал обновления",kind:"duration"},
 latency_test_url:{group:"updates",label:"URL проверки задержки",kind:"latency_url"},
 log_level:{group:"service",label:"Уровень логов",choices:["trace","debug","info","warn","error","fatal","panic"]},
 enable_yacd:{group:"service",label:"Включить YACD",choices:["1","0"]},
 enable_yacd_wan_access:{group:"service",label:"Доступ к YACD с WAN",choices:["1","0"]},
 yacd_secret_key:{group:"service",label:"Ключ Clash API",kind:"yacd_key"},
 config_path:{group:"service",label:"Путь конфигурации ядра",kind:"core_path",file:"config.json",
  choices:["/etc/sing-box/config.json","/tmp/sing-box/config.json"]},
 cache_path:{group:"service",label:"Путь кеша ядра",kind:"core_path",file:"cache.db",
  choices:["/usr/share/sing-box/cache.db","/tmp/sing-box/cache.db"]}
};
let configGroups={dns:"DNS",net:"Сеть",traffic:"Трафик",updates:"Обновления",service:"Служба"};
let configuredLuCI=trim(fs.readfile(dir+"luci_url")||"");
let originalUrlRows=match(configuredLuCI,/^https?:\/\/[^[:space:]<>@]+$/)&&require("core.url").host(configuredLuCI)
 ? [[{text:"Открыть в LuCI",url:configuredLuCI}]]:[];
function saveControls(){
 return [[button("Сохранить","save"),button("Сброс","reset")],[button("Сохранить и применить","apply")]];
}
function settingValue(value){
 return value=="1"?"Вкл.":value=="0"?"Выкл.":label(join(", ",listOf(value))||"по умолчанию",85);
}
function yacdLink(){
 let c=uci.cursor();
 if(c.get("forkop","settings","enable_yacd")!="1")return null;
 let lan=cmd("ifstatus lan"),address=lan?.["ipv4-address"]?.[0]?.address;
 if(!address||!require("core.ip").valid_ip(address))return null;
 return {text:"Открыть YACD",url:"http://"+address+":"+require("singbox.constants").CLASH_API_CONTROLLER_PORT+"/ui/"};
}
function settingsCard(group,note){
 let c=cursor(),s=c.get_all("forkop","settings"),rows=[],lines=[];
 if(note)push(lines,note);
 let notice=draftNotice();
 if(notice)push(lines,notice);
 if(configGroups[group]){
  for(let key,f in configFields){
   if(f.group!=group)continue;
   let value=key=="latency_test_url"?(require("core.url").host(s[key]||"")||"по умолчанию"):
    f.kind=="yacd_key"?(s[key]?"задан":"не задан"):settingValue(s[key]);
   push(lines,f.label+": "+value);
   push(rows,[button(f.label,"config:"+key)]);
  }
  if(group=="dns")push(rows,[button("Маршрут DNS","dnsform:settings"),button("Статические записи","dnshosts")]);
  if(group=="net")push(rows,[button("Исключения устройств","netexclude")]);
  if(group=="service"){let link=yacdLink();if(link)push(rows,[link]);}
  if(group=="updates")push(rows,[button("Маршрут загрузки списков","dlroute:lists"),button("Маршрут профилей WARP","dlroute:warp")]);
  push(rows,[button("‹ Настройки","settings")]);
 }else{
  push(lines,"Выберите группу параметров.");
  for(let key,text in configGroups)push(rows,[button(text,"cfg:"+key)]);
  push(rows,[button("Подписки","subs")]);
 }
 push(rows,...saveControls(),...originalUrlRows,back());
 return card("⚙️ Настройки"+(configGroups[group]?" · "+configGroups[group]:""),join("\n",lines),rows);
}
function settingPrompt(key){
 let f=configFields[key];
 if(!f)return settingsCard();
 let rows=[],value=cursor().get("forkop","settings",key);
 if(key=="latency_test_url"){
  editing={configKey:key,until:time()+180};
  return card(f.label,"Текущий сервер · "+(require("core.url").host(value||"")||"по умолчанию")+
   "\nПришлите полный URL HTTP или HTTPS. Его будут использовать общие замеры задержки.",
   [[button("Вернуть адрес по умолчанию","dlreseturl")],[button("‹ Обновления","cfg:updates")]]);
 }
 if(f.kind=="yacd_key"){
  editing={configKey:key,until:time()+180};
  push(rows,[button("Сгенерировать","cfgkeygen")]);
  if(value)push(rows,[button("Очистить ключ в черновике","cfgkeyclear")]);
  push(rows,[button("‹ Служба","cfg:service")]);
  return card(f.label,(value?"Ключ задан.":"Ключ не задан.")+
   "\nПришлите новый ключ одним сообщением. Бот удалит сообщение с ключом перед сохранением.",rows);
 }
 if(f.choices){
  for(let i=0;i<length(f.choices);i++)
   push(rows,[button((f.choices[i]==value?"✓ ":"")+settingValue(f.choices[i]),"cfgset:"+key+":"+i)]);
 }
 if(!f.choices||f.kind=="core_path"){
  editing={configKey:key,until:time()+180};
 }
 push(rows,[button("‹ "+configGroups[f.group],"cfg:"+f.group)]);
 let hint=f.kind=="core_path"?"Выберите готовый путь или пришлите свой абсолютный путь к файлу "+f.file+".":
  key=="bootstrap_dns_server"?"Пришлите один или несколько адресов через пробел или по строкам. Для Bootstrap DNS нужен IP-адрес. Например, 1.1.1.1 или tls://9.9.9.9.":
  f.choices?"":"Пришлите новое значение одним сообщением.";
 return card(f.label,"Сейчас: "+settingValue(value)+(hint?"\n\n"+hint:""),rows);
}
function setConfig(key,text,choice,messageId){
 let f=configFields[key];
 if(!f)return settingsCard();
 let value=text,valid=false;
 if(f.kind=="yacd_key"){
  if(choice=="clear"){value="";valid=true;}
  else if(choice=="generate"){value=randomHex(16);valid=true;}
  else{
   if(mode=="run"&&(!messageId||!api("deleteMessage",{chat_id:owner,message_id:messageId})?.ok))
    return settingsCard(f.group,"Telegram не удалил сообщение с ключом. Удалите его в чате. Черновик не изменён.");
   valid=length(text)<=512&&!!match(text||"",/^[!-~]+$/);
  }
 }else if(choice!=null){
  valid=!!f.choices&&match(choice,/^[0-9]+$/)&&int(choice)<length(f.choices);
  if(valid)value=f.choices[int(choice)];
 }else if(f.kind=="core_path"){
  let parts=filter(split(text||"","/"),v=>length(v)>0),baseName=parts[-1]||"";
  valid=length(text)<=4095&&match(text,/^\/[a-zA-Z0-9_./-]+$/)&&length(parts)>1&&
   index(parts,"..")<0&&substr(baseName,-length(f.file))==f.file&&substr(text,-1)!="/";
 }else if(!f.choices&&length(text)<=700){
  let values=split(trim(text),/[[:space:],]+/);
  if(f.kind=="dns"){
   let dns=require("singbox.dns"),ipOnly=key=="bootstrap_dns_server",needsQuic=false;
   value=[];
   for(let v in values){
    let parsed=dns.parse_server_uri(v,ipOnly);
    if(parsed.unsupported)return settingsCard(f.group,ipOnly?
     "Проверьте список Bootstrap DNS. Укажите IP-адреса, при необходимости с протоколом и портом.":
     "Проверьте список DNS-серверов. Адрес или протокол не поддерживается.");
    if(index(["quic","h3"],parsed.type)>=0)needsQuic=true;
    if(index(value,v)<0)push(value,v);
   }
   if(needsQuic&&index(cmd("forkop get_core_features")?.tags||[],"with_quic")<0)
    return settingsCard(f.group,"Установленное ядро не подтвердило поддержку DNS через QUIC или HTTP/3.");
   valid=length(value)>0;
  }else if(index(["interfaces","interface","device","devices"],f.kind)>=0){
   let names=substr(f.kind,0,6)=="device"?(fs.lsdir("/sys/class/net")||[]):netNames();
   let many=f.kind=="interfaces"||f.kind=="devices";
   valid=length(values)>0&&(many||length(values)==1)&&!length(filter(values,v=>index(names,v)<0));
   value=many?values:values[0];
  }else if(f.kind=="latency_url"){
   let url=require("core.url"),scheme=lc(url.scheme(text)||"");
   valid=index(["http","https"],scheme)>=0&&!!url.host(text)&&length(text)<=440&&!match(text,/[[:space:]<>]/);
  }else if(f.kind=="duration")valid=!!match(text,/^[0-9]{1,6}(ms|s|m|h|d)$/)&&int(text)>0;
  else if(f.kind=="integer")valid=!!match(text,/^[0-9]{1,6}$/);
 }
 if(!valid)return settingsCard(f.group,"Проверьте формат значения.");
 let c=cursor();
 if(index(["enable_yacd","enable_yacd_wan_access","yacd_secret_key"],key)>=0){
  let settings=c.get_all("forkop","settings");
  settings[key]=value;
  if(key=="enable_yacd_wan_access"&&value=="1"&&settings.enable_yacd!="1")
   return settingsCard(f.group,"Сначала включите YACD в черновике.");
  if(settings.enable_yacd=="1"&&settings.enable_yacd_wan_access=="1"&&!settings.yacd_secret_key)
   return settingsCard(f.group,"Для доступа к YACD с WAN задайте ключ Clash API.");
 }
 if(key=="enable_badwan_interface_monitoring"&&value=="1"){
  let common=require("core.common"),available=netNames();
  let names=filter(common.words(c.get("forkop","settings","badwan_monitored_interfaces")),v=>index(available,v)>=0);
  if(!length(names)&&index(available,"wan")>=0)names=["wan"];
  if(!length(names))return settingsCard("net","Сначала укажите WAN-интерфейс для контроля.");
  if(!c.set("forkop","settings","badwan_monitored_interfaces",names))die("WAN interfaces");
 }
 if(f.kind=="yacd_key"&&value==""){
  if(c.get("forkop","settings",key)!=null)c.delete("forkop","settings",key);
 }else if(!c.set("forkop","settings",key,value))die("config option");
 if(!c.commit("forkop"))die("config commit");
 return settingsCard(f.group,"Изменено в черновике.");
}
let tunnelProtocols,isTunnel,chooseTunnelSubnet;
let managedProtocols={
 mixed:"HTTP / SOCKS5 (Mixed)",vless:"VLESS",vmess:"VMess",shadowsocks:"Shadowsocks",
 trojan:"Trojan",hysteria2:"Hysteria2",tuic:"TUIC",anytls:"AnyTLS",
 wireguard:"WireGuard",amneziawg:"AmneziaWG",openvpn:"OpenVPN",tailscale:"Tailscale",json_inbound:"JSON-вход",mieru:"Mieru",naive:"NaiveProxy",trusttunnel:"TrustTunnel"
};
let vpnServerDomains=["www.microsoft.com","www.apple.com","swdist.apple.com","www.samsung.com",
 "www.nvidia.com","www.amd.com","www.tesla.com","dl.google.com","www.bing.com","www.wolframalpha.com"];
let vpnTextFields={
 reality_short_id:"Short ID",
 label:"Имя сервера",listen:"Адрес прослушивания",listen_port:"Порт",
 public_host:"Публичный адрес",tls_server_name:"SNI",
 tls_certificate:"Путь к сертификату",tls_key:"Путь к ключу",transport_path:"Путь транспорта",transport_host:"Хост транспорта",transport_service_name:"Имя службы gRPC"
};
function childrenOfServer(c,id){
 return filter(items(c,"server_client"),v=>v.server==id);
}
function vpnReturn(id){return [button("‹ Сервер","vpnedit:"+id)];}
let vpnParamIds,clientLinks,sendQr;
function vpnCard(note){
 let c=cursor(),servers=items(c,"server"),checked=cmd("forkop check_servers"),lines=[],rows=[];
 if(note)push(lines,note);
 push(lines,"Серверов в черновике: "+length(servers),
  checked?"Проверено работающих серверов: "+length(checked.items||[]):"Проверка слушателей недоступна.");
 if(checked?.behind_cgnat)push(lines,"WAN за CGNAT.");
 for(let server in slice(servers,0,20)){
  let id=server[".name"],name=server.label||id;
  push(lines,(server.enabled=="0"?"○ ":"✓ ")+name+" · "+(server.protocol||"—")+(server.listen_port?" · "+server.listen_port:""));
  push(rows,[button("Изменить "+label(name),"vpnedit:"+id)]);
 }
 push(rows,[button("＋ Добавить сервер","vpnnew"),button("Проверить серверы","vpn")],...saveControls(),...originalUrlRows,back());
 return card("VPN-сервер",join("\n",lines),rows);
}
function vpnEditor(id,note){
 let c=cursor(),s=c.get_all("forkop",id);
 if(s?.[".type"]!="server")return vpnCard("Сервер не найден.");
 let protocol=s.protocol,managed=managedProtocols[protocol]!=null,rows=[],lines=[];
 if(note)push(lines,note,"");
 let notice=draftNotice();
 if(notice)push(lines,notice);
 push(lines,"Протокол: "+(managedProtocols[protocol]||protocol||"—"),s.enabled=="0"?"○ Выключен":"✓ Включён");
 if(protocol=="tailscale"){
  push(lines,"Узел: "+(s.tailscale_hostname||"по умолчанию"));
 }else{
  let wg=protocol=="wireguard"||protocol=="amneziawg";
  let listen=wg?"все интерфейсы":s.listen||"::";
  let network=wg?"UDP":protocol=="openvpn"?uc(s.openvpn_network||"udp"):
   index(["hysteria2","tuic"],protocol)>=0?"UDP":s.transport||"TCP";
  push(lines,"Прослушивание: "+listen+" · порт "+(s.listen_port||"—"),
   "Публичный адрес: "+(s.public_host||"—"),"Защита: "+(s.security||"—")+" · Транспорт: "+network,
   "Порт открыт с WAN: "+(s.open_firewall=="0"?"нет":"да"),"Клиенты: "+length(childrenOfServer(c,id)));
 }
 push(rows,[button(s.enabled=="0"?"Включить":"Выключить","vpntoggle:"+id),button("Имя","vpntext:"+id+":label")]);
 if(protocol=="json_inbound"){
  push(rows,[button("Конфигурация JSON","vpnjson:"+id),button("Доступ с WAN","vpnwan:"+id)]);
 }else if(protocol=="tailscale"){
  push(rows,[button("Настроить Tailscale","tailcfg:"+id),button("Маршрутизация","vpnrouting:"+id)]);
 }else if(managed){
  if(protocol!="wireguard"&&protocol!="amneziawg")push(rows,[button("Адрес","vpntext:"+id+":listen"),button("Порт","vpntext:"+id+":listen_port")]);
  else push(rows,[button("Порт WireGuard","vpntext:"+id+":listen_port")]);
  push(rows,[button("Публичный адрес","vpntext:"+id+":public_host"),button("Доступ с WAN","vpnwan:"+id)],
   [button("Клиенты","vpnclients:"+id),button("Маршрутизация","vpnrouting:"+id)]);
  if(isTunnel(s))push(rows,[button("Туннель","tunnel:"+id)]);
  else push(rows,[button("Защита","vpnsecurity:"+id)]);
  if(index(["vless","vmess","trojan"],protocol)>=0)push(rows,[button("Транспорт","vpntransport:"+id)]);
  if(length(vpnParamIds(s)))push(rows,[button("Параметры VPN","vpnp:"+id)]);
 }
 push(rows,[button("Удалить сервер","vpndel:"+id)],...saveControls(),...originalUrlRows,[button("‹ VPN-сервер","vpn")]);
 return card(s.label||id,join("\n",lines),rows);
}
function freeServerPort(c){
 let reserved=["22","53","80","443","1602","1603","1604","1605","4536","9090"];
 for(let s in items(c,"server"))if(s.listen_port)push(reserved,s.listen_port);
 for(let name in ["tcp","tcp6","udp","udp6"])for(let line in split(fs.readfile("/proc/net/"+name)||"","\n")){
  let m=match(line,/^\s*[0-9]+:\s+[0-9A-Fa-f]+:([0-9A-Fa-f]+)/);
  if(m)push(reserved,""+int(m[1],16));
 }
 for(let port=2080;port<2180;port++)if(index(reserved,""+port)<0)return ""+port;
 return null;
}
function coreSupportsServer(protocol){
 let f=cmd("forkop get_core_features");
 if(index(["mixed","vless","shadowsocks","trojan","json_inbound"],protocol)>=0)return true;
 let endpoint=protocol=="openvpn"?"openvpn-server":protocol;
 return !!(f?.known&&(f?.types?.inbound?.[protocol]||f?.types?.endpoint?.[endpoint]));
}
function newVpn(c,protocol){
 if(!managedProtocols[protocol]||!coreSupportsServer(protocol))return vpnCard("Протокол недоступен в установленном ядре.");
 if(length(items(c,"server"))>=20)return vpnCard("В редакторе доступно до 20 серверов.");
 let id="srv_tg"+seq,port=freeServerPort(c);
 if(!port)return vpnCard("Свободный порт для черновика не найден.");
 if(c.get("forkop",id)||!c.set("forkop",id,"server"))die("server");
 let tls=index(["trojan","hysteria2","tuic","anytls","naive","trusttunnel"],protocol)>=0;
 let options={label:"Сервер "+seq,protocol,enabled:"0",listen:defaultListenAddress(),listen_port:port,
  open_firewall:"0",security:tls?"tls":"none",routing_mode:"rules"};
 if(protocol=="mixed")options.mixed_auth_enabled="1";
 if(protocol=="shadowsocks")options.shadowsocks_method="aes-256-gcm";
 if(tls)options.tls_certificate_source="custom";
 if(isTunnel({protocol})){
  let subnet=chooseTunnelSubnet(c);
  if(!subnet)return vpnCard("Свободная подсеть для туннеля не найдена.");
  options.tunnel_address=[subnet];options.tunnel_all_traffic="1";
  if(protocol=="openvpn")options.openvpn_network="udp";
 }
 if(protocol=="tailscale"){delete options.listen;delete options.listen_port;options.tailscale_hostname="forkop-"+seq;}
 for(let key,value in options)if(!c.set("forkop",id,key,value))die("create server");
 if(!c.commit("forkop"))die("commit server");
 return vpnEditor(id,"Сервер добавлен в черновик выключенным.");
}
function setVpn(id,key,value){
 let c=cursor(),s=c.get_all("forkop",id);
 if(s?.[".type"]!="server")return vpnCard("Сервер не найден.");
 let fail=function(text){return vpnEditor(id,text);};
 if(key=="enabled"){
  value=s.enabled=="0"?"1":"0";
  if(value=="1"&&managedProtocols[s.protocol]){
   if(s.protocol=="json_inbound"&&!s.inbound_json)return fail("Сначала заполните JSON-вход.");
   if(s.protocol!="tailscale"&&s.protocol!="json_inbound"&&!length(childrenOfServer(c,id))&&!(s.protocol=="mixed"&&s.mixed_auth_enabled=="0"))return fail("Перед включением добавьте клиента.");
   if(isTunnel(s)&&!length(listOf(s.tunnel_address)))return fail("Укажите адрес туннеля.");
   if(s.security=="reality"&&(!s.reality_private_key||!s.tls_server_name))return fail("Настройте SNI и создайте ключи Reality.");
   if(s.security=="tls"&&s.tls_certificate_source=="custom"&&(!s.tls_certificate||!s.tls_key))
    return fail("Укажите сертификат и ключ TLS.");
  }
 }else if(key=="listen_port"){
  if(!match(value,/^[0-9]{1,5}$/)||int(value)<1||int(value)>65535)return fail("Введите порт от 1 до 65535.");
  value=""+int(value);
  if(index(["53","1602","1603","1604","1605","4536","9090"],value)>=0||
     length(filter(items(c,"server"),x=>x[".name"]!=id&&x.listen_port==value)))
    return fail("Этот порт зарезервирован или уже задан другому серверу.");
 }else if(key=="label"){
  if(!length(value)||length(value)>64||match(value,/[[:cntrl:]\/]/)||length(filter(items(c,"server"),v=>v[".name"]!=id&&v.label==value)))
   return fail("Введите уникальное имя без косой черты, длиной до 64 байт.");
 }else if(key=="reality_short_id"){
  if(s.security!="reality"||!match(value,/^([0-9a-fA-F]{2}){1,8}$/))return fail("Введите до 16 шестнадцатеричных символов чётной длины.");
  value=[lc(value)];
 }else if(key=="listen"){
  if(!require("core.ip").valid_ip(value))return fail("Введите IPv4 или IPv6.");
 }else if(key=="public_host"||key=="tls_server_name"||key=="transport_host"){
  if(!match(value,/^[a-zA-Z0-9]([a-zA-Z0-9.-]{0,251}[a-zA-Z0-9])?$/))return fail("Введите адрес или имя хоста без пути и порта.");
 }else if(key=="transport_path"){
  if(length(value)>128||!match(value,/^\/[a-zA-Z0-9._~\/-]*$/))return fail("Введите путь, например /ws.");
 }else if(key=="transport_service_name"){
  if(!match(value,/^[a-zA-Z0-9_.-]{1,96}$/))return fail("Введите имя службы gRPC латиницей.");
 }else if(key=="tls_certificate"||key=="tls_key"){
  if(!match(value,/^\/[a-zA-Z0-9_.\/-]+$/)||index(value,"..")>=0||fs.stat(value)?.type!="file")return fail("На роутере нужен существующий файл по абсолютному пути.");
 }else if(index(["open_firewall","routing_mode","routing_section","security","transport","transport_xhttp_mode"],key)<0)return fail("Поле недоступно.");
 if(!c.set("forkop",id,key,value)||!c.commit("forkop"))die("vpn");
 return vpnEditor(id,"Изменено в черновике.");
}
function clientScope(c,id,clientId){
 let client=c.get_all("forkop",clientId);
 return client?.[".type"]=="server_client"&&client.server==id?client:null;
}
function validClientName(c,id,name,except){
 return match(name,/^[a-zA-Z0-9_.-]{1,48}$/)&&!length(filter(childrenOfServer(c,id),x=>x[".name"]!=except&&lc(x.name)==lc(name)));
}
function clientList(id,note){
 let c=cursor(),s=c.get_all("forkop",id);
 if(s?.[".type"]!="server")return vpnCard();
 let clients=childrenOfServer(c,id),rows=[[button("＋ Добавить клиента","clientnew:"+id)]];
 for(let client in slice(clients,0,20))push(rows,[button(label(client.name||client[".name"],35),"client:"+id+":"+client[".name"])]);
 push(rows,vpnReturn(id));
 return card("Клиенты · "+(s.label||id),(note?note+"\n\n":"")+"Клиентов: "+length(clients),rows);
}
function clientCard(id,clientId){
 let c=cursor(),client=clientScope(c,id,clientId);
 if(!client)return clientList(id,"Клиент не найден.");
 let ref=id+":"+clientId,rows=[];
 let server=c.get_all("forkop",id);
 if(isTunnel(server))push(rows,[button("Получить профиль","clientprofile:"+ref)]);
 if(index(["wireguard","amneziawg"],server.protocol)>=0)push(rows,[button("QR-код профиля","clientqwg:"+ref)]);
 if(client.uuid||client.password)push(rows,[button("Показать данные подключения","clientshow:"+ref)]);
 if(length(clientLinks(server,client)))push(rows,[button("QR-коды подключения","clientqr:"+ref)]);
 push(rows,[button("Изменить данные","clcfg:"+ref)]);
 push(rows,[button("Маршрутизация клиента","clientroute:"+ref)],[button("Удалить клиента","clientdel:"+ref)],[button("‹ Клиенты","vpnclients:"+id)]);
 return card("Клиент",client.name,rows);
}
let clientEditLabels={name:"Имя",uuid:"UUID",password:"Пароль",flow:"Режим VLESS"};
function visionClientSupported(server){
 return server?.protocol=="vless"&&index(["tls","reality"],server.security)>=0&&
  index(["tcp","raw"],server.transport||"tcp")>=0&&server.multiplex_enabled!="1";
}
function clientEditFields(server){
 let fields=require("singbox.servers").CLIENT_FIELDS[server?.protocol]||[];
 return ["name",...filter(fields,f=>f=="uuid"||(f=="password"&&!(server.protocol=="mixed"&&server.mixed_auth_enabled=="0"))),
  ...(server?.protocol=="vless"?["flow"]:[])];
}
function clientEdit(id,clientId,key,note){
 let c=cursor(),client=clientScope(c,id,clientId),server=c.get_all("forkop",id),fields=clientEditFields(server);
 if(!client)return clientList(id,"Клиент не найден.");
 let ref=id+":"+clientId,rows=[],lines=[client.name];
 if(note)push(lines,note);
 if(key==null){
  for(let f in fields)push(rows,[button(clientEditLabels[f],"clcfg:"+ref+":"+f)]);
  push(rows,[button("‹ Клиент","client:"+ref)]);
  return card("Данные клиента",join("\n",lines),rows);
 }
 if(index(fields,key)<0)return clientEdit(id,clientId);
 if(key=="flow"){
  let options=[button("Без режима","clflow:"+ref+":off")];
  if(visionClientSupported(server))push(options,button("XTLS Vision","clflow:"+ref+":vision"));
  else push(lines,"Для XTLS Vision нужны TCP, TLS или Reality и выключенный Multiplex.");
  push(rows,options);
  push(lines,"Сейчас · "+(client.flow||"без режима"));
 }else{
  editing={clientEdit:{id,clientId,key},until:time()+180};
  push(lines,key=="password"?"Пришлите новый пароль. Бот удалит сообщение перед записью.":"Пришлите новое значение одним сообщением.");
  push(rows,[button("Сгенерировать","clgen:"+ref+":"+key)]);
 }
 push(rows,[button("‹ Данные клиента","clcfg:"+ref)]);
 return card(clientEditLabels[key],join("\n",lines),rows);
}
function clientCredential(server,field){
 if(field=="uuid")return trim(fs.readfile("/proc/sys/kernel/random/uuid")||"");
 if(field=="password"){
  let bytes=server.protocol=="shadowsocks"?require("singbox.servers").SHADOWSOCKS_2022_KEY_BYTES[server.shadowsocks_method]:null;
  return bytes?b64enc(serverRandom(bytes)):randomHex(16);
 }
 return "";
}
function saveClientEdit(input,message,choice){
 let id=input.id,clientId=input.clientId,key=input.key,c=cursor();
 let client=clientScope(c,id,clientId),server=c.get_all("forkop",id);
 if(message&&key=="password"&&mode=="run"&&!api("deleteMessage",{chat_id:owner,message_id:message.message_id})?.ok)
  return clientEdit(id,clientId,null,"Удалите сообщение с паролем вручную. Черновик не изменён.");
 if(!client||index(clientEditFields(server),key)<0)return clientList(id,"Поле недоступно.");
 let value=key=="password"?(message?.text||""):trim(message?.text||""),valid=false;
 if(choice=="generate"){
  if(key=="name"){
   for(let i=1;i<=21;i++)if(validClientName(c,id,"client-"+i,clientId)&&client.name!="client-"+i){
    value="client-"+i;break;
   }
  }else value=clientCredential(server,key);
 }
 if(key=="name")valid=validClientName(c,id,value,clientId);
 if(key=="uuid")valid=!!match(value,/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i);
 if(key=="password"){
  let bytes=server.protocol=="shadowsocks"?require("singbox.servers").SHADOWSOCKS_2022_KEY_BYTES[server.shadowsocks_method]:null;
  valid=!!(value&&length(value)<=256&&!match(value,/[[:cntrl:]]/));
  if(bytes){
   let raw=valid&&match(value,/^[A-Za-z0-9+\/=]+$/)?b64dec(value):null;
   valid=!!raw&&length(raw)==bytes&&b64enc(raw)==value;
  }
 }
 if(key=="flow"){
  valid=choice=="off"||(choice=="vision"&&visionClientSupported(server));
  value=choice=="vision"?"xtls-rprx-vision":"";
 }
 if(!valid)return clientEdit(id,clientId,null,"Проверьте значение. Черновик не изменён.");
 if(key=="flow"&&!value){if(client.flow!=null)c.delete("forkop",clientId,key);}
 else if(!c.set("forkop",clientId,key,value))die("client edit");
 if(!c.commit("forkop"))die("client edit commit");
 return clientEdit(id,clientId,null,"Изменено в черновике.");
}
function newClient(id,name){
 let c=cursor(),s=c.get_all("forkop",id);
 if(s?.[".type"]!="server"||!managedProtocols[s.protocol])return clientList(id,"Для этого протокола используйте форму LuCI.");
 if(!validClientName(c,id,name)||length(childrenOfServer(c,id))>=20)return clientList(id,"Введите уникальный логин латиницей, цифрами, точками, дефисами или подчёркиваниями.");
 let child="cl_tg"+seq,fieldMap=require("singbox.servers").CLIENT_FIELDS[s.protocol];
 if(c.get("forkop",child)||!c.set("forkop",child,"server_client")||!c.set("forkop",child,"server",id)||!c.set("forkop",child,"name",name))die("client");
 for(let field in (isTunnel(s)?[]:fieldMap)){
  let value=clientCredential(s,field);
  if(!value||!c.set("forkop",child,field,value))die("client credentials");
 }
 if(!c.commit("forkop"))die("client commit");
 return clientList(id,"Клиент добавлен в черновик.");
}
function base64Url(value){
 return replace(replace(replace(b64enc(value),/\+/g,"-"),/\//g,"_"),/=+$/,"");
}
function taggedField(tag,value){
 let n=length(value),head=n<64?chr(n):n<16384?chr(64|(n>>8))+chr(n&255):chr(128|(n>>24))+chr((n>>16)&255)+chr((n>>8)&255)+chr(n&255);
 return chr(tag)+head+value;
}
clientLinks=function(s,v){
 let host=s.public_host||s.listen;
 if(!host||host=="::"||host=="0.0.0.0"||!s.listen_port)return [];
 let address=index(host,":")>=0?"["+host+"]":host,protocol=s.protocol,security=s.security||"none";
 let user=encode(v.name||""),password=encode(v.password||""),uuid=encode(v.uuid||"");
 let selfSigned=security=="tls"&&s.tls_certificate_source!="custom"&&protocol!="naive",fingerprint=s.tls_self_signed_sha256;
 if(selfSigned&&!fingerprint)return [];
 let transportName=s.transport&&s.transport!="raw"?s.transport:"tcp",
  transport={type:transportName},tls={};
 if(index(["ws","http","httpupgrade","xhttp"],transportName)>=0){
  transport.path=s.transport_path||(transportName=="xhttp"?"/":"");
  transport.host=s.transport_host;
 }
 if(transportName=="grpc")transport.serviceName=s.transport_service_name;
 if(transportName=="xhttp")transport.mode=s.transport_xhttp_mode||"auto";
 if(security!="none"){
  tls.sni=s.tls_server_name;
  tls.alpn=join(",",listOf(s.tls_alpn));
  if(security=="reality"){
   tls.pbk=s.reality_public_key;tls.sid=listOf(s.reality_short_id)[0];tls.fp=s.client_fingerprint||"chrome";
   if(!tls.pbk||!tls.sid)return [];
  }
  if(selfSigned){tls.insecure="1";tls.pcs=fingerprint;}
 }
 let share=function(scheme,auth,params){
  let query=[];
  for(let key,val in params)if(val!=null&&val!="")push(query,encode(key)+"="+encode(""+val));
  return scheme+"://"+(auth?auth+"@":"")+address+":"+s.listen_port+(length(query)?"?"+join("&",query):"")+"#"+user;
 };
 if(protocol=="mixed"){
  let auth=s.mixed_auth_enabled!="0"&&password?user+":"+password:"";
  return [share("socks5",auth,{}),share("http",auth,{})];
 }
 if(protocol=="vless"&&uuid)
  return [share("vless",uuid,{...tls,...transport,security,encryption:"none",flow:v.flow=="none"?"":v.flow})];
 if(protocol=="vmess"&&uuid)
  return ["vmess://"+replace(b64enc(sprintf("%J",{v:"2",ps:v.name,add:host,port:s.listen_port,id:v.uuid,aid:"0",scy:"auto",net:transportName,type:"none",
   host:transport.host||"",path:transport.path||transport.serviceName||"",tls:security=="tls"?"tls":"",sni:tls.sni||"",alpn:tls.alpn||"",
   ...(selfSigned?{insecure:"1",pcs:fingerprint}:{})})),/=+$/,"")];
 if(protocol=="shadowsocks"&&v.password){
  let method=s.shadowsocks_method||"aes-256-gcm",secret=substr(method,0,5)=="2022-"?s.shadowsocks_psk+":"+v.password:v.password;
  if(substr(method,0,5)=="2022-"&&!s.shadowsocks_psk)return [];
  return [share("ss",base64Url(method+":"+secret),{})];
 }
 if(protocol=="trojan"&&password){
  if(transport.serviceName){transport["grpc-service-name"]=transport.serviceName;delete transport.serviceName;}
  return [share("trojan",password,{...tls,...transport,security})];
 }
 if(protocol=="hysteria2"&&password){
  if(selfSigned)tls.pinSHA256=fingerprint;
  delete tls.pcs;
  if(s.hysteria2_obfs_type){tls.obfs=s.hysteria2_obfs_type;tls["obfs-password"]=s.hysteria2_obfs_password;}
  return [share("hysteria2",password,tls)];
 }
 if(protocol=="tuic"&&uuid&&password){delete tls.pcs;return [share("tuic",uuid+":"+password,{...tls,congestion_control:s.tuic_congestion_control})];}
 if(protocol=="anytls"&&password){delete tls.pcs;return [share("anytls",password,tls)];}
 if(protocol=="naive"&&password)return [share(s.naive_network=="udp"?"naive+quic":"naive+https",user+":"+password,tls)];
 if(protocol=="mieru"&&password)
  return ["mierus://"+user+":"+password+"@"+address+"?profile="+encode(s.label||"Forkop")+"&port="+s.listen_port+"&protocol="+encode(s.mieru_transport||"TCP")+"#"+user];
 if(protocol=="trusttunnel"&&password){
  let blob=taggedField(0,chr(1))+taggedField(1,s.tls_server_name||host)+taggedField(2,address+":"+s.listen_port)+
   taggedField(5,v.name)+taggedField(6,v.password);
  if(selfSigned){
   let pem=s.tls_self_signed_certificate||"";
   if(!match(pem,/-----BEGIN CERTIFICATE-----/))return [];
   let der=b64dec(replace(replace(pem,/-----[A-Z ]+-----/g,""),/[[:space:]]+/g,""));
   if(!der)return [];
   blob+=taggedField(8,der);
  }
  if(s.trusttunnel_network=="udp")blob+=taggedField(9,chr(2));
  if(v.name)blob+=taggedField(12,v.name);
  return ["tt://?"+base64Url(blob)];
 }
 return [];
};
function showClient(id,clientId){
 let c=cursor(),s=c.get_all("forkop",id),v=clientScope(c,id,clientId);
 if(!v||s?.[".type"]!="server")return clientList(id);
 let host=s.public_host||s.listen,lines=["Сервер: "+host+":"+s.listen_port,"Протокол: "+s.protocol,"Клиент: "+v.name];
 if(v.uuid)push(lines,"UUID: "+v.uuid);
 if(v.password)push(lines,"Пароль: "+v.password);
 if(s.tls_server_name)push(lines,"SNI: "+s.tls_server_name);
 if(s.reality_public_key)push(lines,"Публичный ключ Reality: "+s.reality_public_key,"Short ID: "+join(", ",listOf(s.reality_short_id)));
 if(s.shadowsocks_method)push(lines,"Метод: "+s.shadowsocks_method);
 let links=clientLinks(s,v);
 if(length(links))push(lines,"",...links);
 else push(lines,"","Ссылка появится, когда заданы адрес и параметры защиты.");
 let ref=id+":"+clientId,rows=[];
 if(length(links))push(rows,[button("QR-коды подключения","clientqr:"+ref)]);
 push(rows,[button("Скрыть данные","client:"+ref)]);
 return card("Данные подключения",join("\n",lines),rows);
}
function clientQr(id,clientId,choice){
 let c=cursor(),client=clientScope(c,id,clientId),s=c.get_all("forkop",id);
 if(!client)return clientList(id);
 let links=clientLinks(s,client),ref=id+":"+clientId,rows=[];
 for(let i=0;i<length(links);i++){
  let scheme=match(links[i],/^([a-zA-Z0-9+.-]+):\/\//)?.[1]||"ссылка";
  push(rows,[button("QR · "+scheme+(length(links)>1?" "+(i+1):""),"clientqr:"+ref+":"+i)]);
 }
 push(rows,[button("‹ Клиент","client:"+ref)]);
 if(!length(links))return card("QR-коды","Проверьте публичный адрес, порт и настройки защиты.",rows);
 if(choice==null)return card("QR-коды","Выберите ссылку подключения. QR-код содержит данные доступа клиента.",rows);
 let uri=match(choice,/^[0-9]+$/)?links[int(choice)]:null;
 if(!uri||length(uri)>2900)return card("QR-коды","Ссылка недоступна или превышает размер QR-кода.",rows);
 return card("QR-коды",sendQr(uri)?"QR-код отправлен в этот чат.":"Не удалось создать или отправить QR-код.",rows);
}
function pngWord(n){
 return chr((n>>24)&255)+chr((n>>16)&255)+chr((n>>8)&255)+chr(n&255);
}
function pngChunk(type,data){
 let payload=type+data,crc=0xffffffff;
 for(let i=0;i<length(payload);i++){
  crc=crc^ord(payload,i);
  for(let bit=0;bit<8;bit++)crc=(crc>>1)^((crc&1)?0xedb88320:0);
 }
 return pngWord(length(data))+payload+pngWord(crc^0xffffffff);
}
function qrPng(xpm){
 let pixels=[],declared=0;
 for(let line in split(xpm||"","\n")){
  let header=match(line,/^"([0-9]+) ([0-9]+) 2 1",$/);
  if(header&&header[1]==header[2])declared=int(header[1]);
  let row=match(line,/^"([FB]+)"(,|[}];)?$/);
  if(row)push(pixels,row[1]);
 }
 let modules=length(pixels),scale=4,width=modules*scale,raw="";
 if(modules!=declared||modules<21||modules>185)return null;
 for(let row in pixels){
  if(length(row)!=modules)return null;
  let scan=chr(0),part=0,bits=0;
  for(let i=0;i<modules;i++){
   // Each module becomes a four-pixel nibble in the 1-bit grayscale row.
   part=(part<<scale)|(substr(row,i,1)=="B"?15:0);
   bits+=scale;
   if(bits==8){scan+=chr(part);bits=0;part=0;}
  }
  if(bits)scan+=chr(part<<(8-bits));
  for(let i=0;i<scale;i++)raw+=scan;
 }
 let a=1,b=0;
 for(let i=0;i<length(raw);i++){a=(a+ord(raw,i))%65521;b=(b+a)%65521;}
 let stream=chr(120)+chr(1);
 for(let pos=0;pos<length(raw);pos+=65535){
  let n=min(65535,length(raw)-pos),inverse=65535-n;
  stream+=chr(pos+n==length(raw)?1:0)+chr(n&255)+chr(n>>8)+chr(inverse&255)+chr(inverse>>8)+substr(raw,pos,n);
 }
 stream+=pngWord((b<<16)|a);
 return chr(137)+"PNG\r\n"+chr(26)+"\n"+pngChunk("IHDR",pngWord(width)+pngWord(width)+chr(1)+chr(0)+chr(0)+chr(0)+chr(0))+
  pngChunk("IDAT",stream)+pngChunk("IEND","");
}
sendQr=function(uri){
 let input=(mode=="test"?work:tmp)+"client-qr.in",png=input+".png",answer=false;
 try{
  write(input,uri);
  let process=fs.popen("qrencode -t XPM -l L -m 4 -s 1 -r "+input+" -o - 2>/dev/null","r");
  let matrix=process?.read("all");
  let status=process?.close();
  let data=status==0?qrPng(matrix):null;
  if(data){
   write(png,data);
   if(mode=="test")answer=substr(fs.readfile(png)||"",1,3)=="PNG";
   else answer=!!cmd("curl -s --proto '=https' --connect-timeout 5 --max-time 25 --config "+transport+
    "curl-sendPhoto --form 'chat_id="+owner+"' --form 'photo=@"+png+";filename=Forkop-QR.png;type=image/png'")?.ok;
  }
 }catch(e){answer=false;}
 fs.unlink(input);fs.unlink(png);
 return answer;
};
let vpnParams={
 cert:{key:"tls_certificate_source",label:"Источник сертификата",choices:["self_signed","custom"]},
 pem:{key:"tls_certificate",label:"Сертификат TLS",kind:"cert"},
 key:{key:"tls_key",label:"Закрытый ключ TLS",kind:"key",secret:true},
 alpn:{key:"tls_alpn",label:"ALPN",choices:["h3","h2","http/1.1"],multiple:true},
 mux:{key:"multiplex_enabled",label:"Multiplex",choices:["0","1"]},
 pad:{key:"multiplex_padding",label:"Padding",choices:["0","1"]},
 obfs:{key:"hysteria2_obfs_type",label:"Обфускация",choices:["","salamander","gecko"]},
 pass:{key:"hysteria2_obfs_password",label:"Пароль обфускации",kind:"password",secret:true},
 bbr:{key:"hysteria2_bbr_profile",label:"Профиль BBR",choices:["","standard","conservative","aggressive"]},
 up:{key:"hysteria2_up_mbps",label:"Скорость к клиенту, Мбит/с",kind:"speed"},
 down:{key:"hysteria2_down_mbps",label:"Скорость от клиента, Мбит/с",kind:"speed"},
 mask:{key:"hysteria2_masquerade",label:"Маскировка",kind:"url"},
 cc:{key:"tuic_congestion_control",label:"Управление перегрузкой",choices:["cubic","new_reno","bbr"]},
 ssm:{key:"shadowsocks_method",label:"Метод Shadowsocks",choices:["aes-256-gcm","aes-128-gcm","chacha20-ietf-poly1305","2022-blake3-aes-256-gcm","2022-blake3-aes-128-gcm","2022-blake3-chacha20-poly1305"]},
 ssk:{key:"shadowsocks_psk",label:"Ключ сервера Shadowsocks 2022",kind:"sskey",secret:true},
 ma:{key:"mixed_auth_enabled",label:"Авторизация Mixed",choices:["1","0"]},
 nn:{key:"naive_network",label:"Сеть NaiveProxy",choices:["tcp","udp","tcp_udp"]},
 tn:{key:"trusttunnel_network",label:"Сеть TrustTunnel",choices:["tcp","udp","tcp_udp"]},
 mt:{key:"mieru_transport",label:"Транспорт Mieru",choices:["TCP","UDP"]}
};
vpnParamIds=function(s){
 let ids=[];
 if(s.security=="tls"){
  push(ids,"alpn");
  if(s.protocol!="naive")push(ids,"cert");
  if(s.protocol=="naive"||s.tls_certificate_source=="custom")push(ids,"pem","key");
 }
 if(index(["vless","vmess","trojan","shadowsocks"],s.protocol)>=0){
  push(ids,"mux");
  if(s.multiplex_enabled=="1")push(ids,"pad");
 }
 if(s.protocol=="hysteria2"){
  push(ids,"obfs","bbr","up","down","mask");
  if(s.hysteria2_obfs_type)push(ids,"pass");
 }
 if(s.protocol=="tuic")push(ids,"cc");
 if(s.protocol=="mixed")push(ids,"ma");
 if(s.protocol=="naive")push(ids,"nn");
 if(s.protocol=="trusttunnel")push(ids,"tn");
 if(s.protocol=="mieru")push(ids,"mt");
 if(s.protocol=="shadowsocks"){
  push(ids,"ssm");
  if(require("singbox.servers").SHADOWSOCKS_2022_KEY_BYTES[s.shadowsocks_method])push(ids,"ssk");
 }
 return ids;
};
function vpnParamCard(id,note){
 let s=cursor().get_all("forkop",id);
 if(s?.[".type"]!="server")return vpnCard();
 let rows=map(vpnParamIds(s),key=>[button(vpnParams[key].label,"vpnp:"+id+":"+key)]);
 push(rows,vpnReturn(id));
 return card("Параметры VPN",note||s.label||id,rows);
}
function vpnParamPrompt(id,key){
 let s=cursor().get_all("forkop",id),f=vpnParams[key];
 if(s?.[".type"]!="server"||index(vpnParamIds(s),key)<0)return vpnParamCard(id);
 let rows=[],value=s[f.key],notes=[];
 if(f.choices){
  let titles={"0":"Выключено","1":"Включено","":"По умолчанию",self_signed:"Самоподписанный",custom:"Свой сертификат"};
  for(let i=0;i<length(f.choices);i++){
   let opt=f.choices[i],on=f.multiple?index(listOf(value),opt)>=0:(value??f.choices[0])==opt;
   push(rows,[button((on?"✓ ":"")+(titles[opt]??opt),"vpnps:"+id+":"+key+":"+i)]);
  }
  if(f.multiple)push(notes,"Нажмите на протокол, чтобы добавить или убрать его.");
 }else{
  let format={cert:"PEM-сертификат или абсолютный путь к файлу на роутере.",
   key:"Закрытый ключ в PEM или абсолютный путь к файлу на роутере.",
   password:"Пароль обфускации. Бот удалит сообщение с паролем перед сохранением.",
   sskey:"Вставьте ключ Base64 или сгенерируйте новый. Сообщение с ключом будет удалено перед записью.",
   speed:"Целое положительное число. Можно сбросить значение.",
   url:"URL HTTP, HTTPS или file:// к файлу на роутере."};
  push(notes,value?(f.secret||f.kind=="cert"?"Задано":"Сейчас · "+label(value,95)):"Не задано",format[f.kind]);
  editing={vpnParam:{id,key},until:time()+180};
  if(key=="pass"||key=="ssk")push(rows,[button("Сгенерировать","vpnps:"+id+":"+key+":generate")]);
  if(index(["up","down","mask"],key)>=0)push(rows,[button("Сбросить","vpnps:"+id+":"+key+":clear")]);
 }
 push(rows,[button("‹ Параметры VPN","vpnp:"+id)]);
 return card(f.label,join("\n",notes),rows);
}
function vpnTlsMaterial(value,kind){
 if(match(value,/^\/[^[:space:][:cntrl:]]+$/)&&index(value,"..")<0)return fs.stat(value)?.type=="file";
 if(length(value)>4000)return false;
 let body=replace(trim(value),/\r/g,"");
 if(kind=="cert")return !!match(body,/^(-----BEGIN CERTIFICATE-----\n[A-Za-z0-9+\/=\n]+\n-----END CERTIFICATE-----)(\n+-----BEGIN CERTIFICATE-----\n[A-Za-z0-9+\/=\n]+\n-----END CERTIFICATE-----)*$/);
 return !!match(body,/^-----BEGIN (RSA |EC |DSA )?PRIVATE KEY-----\n[A-Za-z0-9+\/=\n]+\n-----END (RSA |EC |DSA )?PRIVATE KEY-----$/);
}
function setVpnParam(id,key,choice,message){
 let c=cursor(),s=c.get_all("forkop",id),f=vpnParams[key];
 if(s?.[".type"]!="server"||index(vpnParamIds(s),key)<0)return vpnParamCard(id);
 let value=trim(message?.text||""),valid=false;
 if(f.choices){
  if(match(choice||"",/^[0-9]$/)&&int(choice)<length(f.choices)){
   value=f.choices[int(choice)];valid=true;
   if(f.multiple){
    let list=listOf(s[f.key]);
    value=index(list,value)>=0?filter(list,v=>v!=value):[...list,value];
   }
  }
 }else if(choice=="clear"&&index(["up","down","mask"],key)>=0){
  value="";valid=true;
 }else if(f.kind=="sskey"){
  let bytes=require("singbox.servers").SHADOWSOCKS_2022_KEY_BYTES[s.shadowsocks_method];
  if(choice=="generate")value=b64enc(serverRandom(bytes));
  let raw=match(value,/^[A-Za-z0-9+\/=]+$/)?b64dec(value):null;
  valid=!!raw&&length(raw)==bytes&&b64enc(raw)==value;
 }else if(choice=="generate"&&key=="pass"){
  value=base64Url(serverRandom(18));valid=length(value)>0;
 }else if(f.kind=="cert"||f.kind=="key"){
  value=replace(value,/\r/g,"");
  valid=vpnTlsMaterial(value,f.kind)&&value!=s[key=="pem"?"tls_key":"tls_certificate"];
 }else if(f.kind=="speed")valid=!!match(value,/^[1-9][0-9]{0,8}$/);
 else if(f.kind=="password")valid=!!match(value,/^[^[:cntrl:]]{1,160}$/);
 else if(f.kind=="url"){
  let url=require("core.url");
  valid=length(value)<=400&&!match(value,/[[:space:]<>]/)&&
   ((index(["http","https"],url.scheme(value))>=0&&!!url.host(value))||match(value,/^file:\/\/\/[^[:space:]]+$/));
 }
 if(message&&f.secret&&mode=="run"&&!api("deleteMessage",{chat_id:owner,message_id:message.message_id})?.ok)
  return vpnParamCard(id,"Telegram не удалил сообщение с секретом. Удалите его в чате. Черновик не изменён.");
 if(!valid)return vpnParamCard(id,"Значение не прошло проверку. Черновик не изменён.");
 if(index(["nn","tn"],key)>=0&&value!="tcp"&&index(cmd("forkop get_core_features")?.tags||[],"with_quic")<0)
  return vpnParamCard(id,"Установленное ядро не подтвердило поддержку QUIC.");
 if(length(value)){if(!c.set("forkop",id,f.key,value))die("vpn option");}
 else if(s[f.key]!=null)c.delete("forkop",id,f.key);
 if(key=="obfs"&&length(value)&&!s.hysteria2_obfs_password){
  let password=base64Url(serverRandom(18));
  if(!length(password)||!c.set("forkop",id,"hysteria2_obfs_password",password))die("obfuscation password");
 }
 if(!c.commit("forkop"))die("vpn option commit");
 let note=key=="ssm"?"Метод изменён в черновике. Для Shadowsocks 2022 проверьте длину ключей сервера и клиентов перед применением.":"Изменено в черновике.";
 return f.multiple?vpnParamPrompt(id,key):vpnParamCard(id,note);
}
function vpnOptions(id,section){
 let c=cursor(),s=c.get_all("forkop",id),rows=[];
 if(s?.[".type"]!="server")return vpnCard();
 if(section=="security"){
  let modes={mixed:["none"],vless:["none","tls","reality"],vmess:["none","tls"],shadowsocks:["none"]};
  for(let mode in (modes[s.protocol]||["tls"]))push(rows,[button((s.security==mode?"✓ ":"")+mode,"vpnsec:"+id+":"+mode)]);
  if(s.security=="tls"||s.security=="reality")push(rows,[button("SNI","vpntext:"+id+":tls_server_name")]);
  if(s.security=="tls")push(rows,[button("TLS и параметры протокола","vpnp:"+id)]);
  if(s.security=="reality")push(rows,[button("Создать пару ключей","vpnkeys:"+id),button("Short ID","vpntext:"+id+":reality_short_id")]);
 }else if(section=="transport"){
  for(let mode in ["tcp","ws","grpc","http","httpupgrade","xhttp"])
   push(rows,[button((s.transport==mode?"✓ ":"")+mode,"vpntrans:"+id+":"+mode)]);
  if(index(["ws","http","httpupgrade","xhttp"],s.transport)>=0)
   push(rows,[button("Путь транспорта","vpntext:"+id+":transport_path"),button("Хост","vpntext:"+id+":transport_host")]);
  if(s.transport=="grpc")push(rows,[button("Имя службы gRPC","vpntext:"+id+":transport_service_name")]);
  if(s.transport=="xhttp")for(let mode in ["auto","packet-up","stream-up","stream-one"])
   push(rows,[button((s.transport_xhttp_mode==mode?"✓ ":"")+mode,"vpnxhttp:"+id+":"+mode)]);
 }else{
  push(rows,[button("По правилам","vpnroute:"+id+":rules"),button("Напрямую","vpnroute:"+id+":direct")]);
  for(let v in slice(filter(secList(c),v=>v.enabled!="0"&&v.action=="connection"),0,12))
   push(rows,[button(label(v.label||v[".name"]),"vpnrsec:"+id+":"+v[".name"])]);
 }
 push(rows,vpnReturn(id));
 let title={security:"Защита",transport:"Транспорт",routing:"Маршрутизация"};
 return card(title[section], "Текущее значение: "+(s[section=="routing"?"routing_mode":section]||"по умолчанию"),rows);
}

tunnelProtocols=["wireguard","amneziawg","openvpn"];
let specialFields={
 tunnel_address:"Адрес сервера в туннеле",tunnel_routes:"Маршруты туннеля",
 tailscale_auth_key:"Ключ авторизации Tailscale",tailscale_hostname:"Имя узла Tailscale",
 tailscale_advertise_routes:"Объявляемые маршруты",tailscale_control_url:"Сервер управления",
 amnezia_config:"Параметры AmneziaWG"
};
isTunnel=function(s){return index(tunnelProtocols,s?.protocol)>=0;};
function validateCidrs(text){
 let values=split(trim(text),/[[:space:],]+/),ip=require("core.ip");
 if(!length(values)||length(values)>24||length(filter(values,v=>!ip.valid_ip_cidr(v))))return null;
 return values;
}
function subnetOfCidr(cidr){
 let parts=split(cidr,"/"),bytes=iptoarr(parts[0]),ip=require("core.ip");
 if(!bytes)return null;
 let network=ip.network_bytes(bytes,int(parts[1]));
 if(length(network)==4)return join(".",network)+"/"+parts[1];
 let chunks=[];
 for(let i=0;i<16;i+=2)push(chunks,sprintf("%x",network[i]*256+network[i+1]));
 return join(":",chunks)+"/"+parts[1];
}
chooseTunnelSubnet=function(c){
 let pools=[];
 for(let s in items(c,"server"))for(let v in listOf(s.tunnel_address))push(pools,v);
 let lan=cmd("ifstatus lan");
 for(let v in lan?.["ipv4-address"]||[])push(pools,v.address+"/"+v.mask);
 let ip=require("core.ip");
 for(let i=0;i<256;i++){
  let host="10.8."+i+".1";
  if(!length(filter(pools,v=>ip.prefix_contains(v,host)||ip.prefix_contains(host+"/24",split(v,"/")[0]))))return host+"/24";
 }
 return null;
};
function tunnelCard(id){
 let c=cursor(),s=c.get_all("forkop",id);
 if(!isTunnel(s))return vpnEditor(id);
 let rows=[
  [button("Адрес туннеля","vpnspecial:"+id+":tunnel_address")],
  [button(s.tunnel_all_traffic=="0"?"✓ Только заданные маршруты":"✓ Весь трафик","vpnswitch:"+id+":tunnel_all_traffic")],
  [button("Маршруты туннеля","vpnspecial:"+id+":tunnel_routes")]
 ];
 if(s.protocol=="openvpn")push(rows,[button("UDP","ovpnnet:"+id+":udp"),button("TCP","ovpnnet:"+id+":tcp")]);
 if(s.protocol=="amneziawg")push(rows,[button("Параметры AmneziaWG","vpnspecial:"+id+":amnezia_config"),button("Сгенерировать","awggen:"+id)]);
 push(rows,vpnReturn(id));
 return card("Туннель", "Адрес: "+join(", ",listOf(s.tunnel_address))+"\nМаршруты: "+(join(", ",listOf(s.tunnel_routes))||"—")+
  (s.protocol=="openvpn"?"\nТранспорт: "+(s.openvpn_network||"udp"):""),rows);
}
function tailscaleServerDetour(id,choice,note){
 let c=cursor(),s=c.get_all("forkop",id);
 if(s?.[".type"]!="server"||s.protocol!="tailscale")return vpnEditor(id);
 let choices=filter(secList(c),v=>v.action=="connection"&&v.enabled!="0");
 if(choice!=null){
  if(choice!="direct"&&!length(filter(choices,v=>v[".name"]==choice)))
   return tailscaleServerDetour(id,null,"Секция недоступна.");
  if(!c.set("forkop",id,"tailscale_detour_enabled",choice=="direct"?"0":"1"))die("tailscale detour");
  if(choice=="direct"){
   if(s.tailscale_detour_section!=null)c.delete("forkop",id,"tailscale_detour_section");
  }else if(!c.set("forkop",id,"tailscale_detour_section",choice))die("tailscale section");
  if(!c.commit("forkop"))die("tailscale commit");
  return tailscaleServerDetour(id,null,"Маршрут изменён в черновике.");
 }
 let active=s.tailscale_detour_enabled=="1"?s.tailscale_detour_section:null;
 let rows=[[button((active?"":"✓ ")+"Напрямую","vpntd:"+id+":direct")]];
 for(let v in choices){
  let ref="vpntd:"+id+":"+v[".name"];
  push(rows,[button((active==v[".name"]?"✓ ":"")+label(v.label||v[".name"],46),ref)]);
 }
 push(rows,[button("‹ Tailscale","tailcfg:"+id)]);
 return card("Сервер координации Tailscale",note||"Выберите маршрут подключения к серверу координации.",rows);
}
function tailscaleCard(id){
 let s=cursor().get_all("forkop",id);
 if(s?.protocol!="tailscale")return vpnEditor(id);
 return card("Tailscale","Имя узла: "+(s.tailscale_hostname||"по умолчанию")+"\nКлюч авторизации: "+(s.tailscale_auth_key?"задан":"не задан")+
  "\nМаршруты: "+(join(", ",listOf(s.tailscale_advertise_routes))||"—"),[
  [button("Ключ авторизации","vpnspecial:"+id+":tailscale_auth_key"),button("Имя узла","vpnspecial:"+id+":tailscale_hostname")],
  [button("Объявляемые маршруты","vpnspecial:"+id+":tailscale_advertise_routes")],
  [button("Маршрут к серверу координации","vpntd:"+id)],
  [button("Сервер управления","vpnspecial:"+id+":tailscale_control_url"),button(s.tailscale_ephemeral=="1"?"✓ Временный узел":"○ Временный узел","vpnswitch:"+id+":tailscale_ephemeral")],
  vpnReturn(id)]);
}
function awgParameters(s){
 let result=[],engine=require("singbox.amnezia");
 let names={jc:"Jc",jmin:"Jmin",jmax:"Jmax",s1:"S1",s2:"S2",s3:"S3",s4:"S4",
  h1:"H1",h2:"H2",h3:"H3",h4:"H4",i1:"I1",i2:"I2",i3:"I3",i4:"I4",i5:"I5",
  header_protection_key:"HeaderProtectionKey",content_padding_addition:"ContentPaddingAddition",
  rekey_after_time:"RekeyAfterTime",rekey_timeout:"RekeyTimeout",reject_after_time:"RejectAfterTime",
  keepalive_timeout:"KeepaliveTimeout",max_handshake_attempts:"MaxHandshakeAttempts",random_trailers:"RandomTrailers",disable_cookies:"DisableCookies"};
 for(let p in engine.PARAMETERS){
  let value=s["amnezia_"+p.key];
  if(value&&(p.kind!="flag"||value=="1"))push(result,names[p.key]+" = "+(p.kind=="flag"?"on":value));
 }
 return result;
}
function setAwg(c,s,text){
 let engine=require("singbox.amnezia"),next={...s},values={};
 if(length(text)>1800)return false;
 for(let line in split(text,"\n")){
  if(!trim(line))continue;
  let m=match(trim(line),/^([a-z0-9_]+)[[:space:]]*=[[:space:]]*(.+)$/);
  if(!m||index(engine.KEYS,m[1])<0||values[m[1]]!=null)return false;
  values[m[1]]=trim(m[2]);next["amnezia_"+m[1]]=values[m[1]];
 }
 if(!length(keys(values))||engine.problem(next,engine.KEYS))return false;
 for(let key,value in values)if(!c.set("forkop",s[".name"],"amnezia_"+key,value))die("amnezia");
 return c.commit("forkop");
}
function setSpecial(id,key,text,specialMessageId){
 let c=cursor(),s=c.get_all("forkop",id),ip=require("core.ip"),v=text;
 if(s?.[".type"]!="server"||!specialFields[key])return vpnCard();
 let fail=function(t){return vpnEditor(id,t);};
 if(key=="amnezia_config"){
  if(s.protocol!="amneziawg"||!setAwg(c,s,text))return fail("Параметры AmneziaWG не прошли проверку.");
  return tunnelCard(id);
 }
 if(index(["tunnel_address","tunnel_routes","tailscale_advertise_routes"],key)>=0){
  if(key=="tailscale_advertise_routes"?s.protocol!="tailscale":!isTunnel(s))return vpnEditor(id);
  v=validateCidrs(text);
  if(!v)return fail("Введите корректные адреса с префиксом, например 10.8.0.1/24.");
  if(key=="tunnel_address"){
   let counts={};
   for(let cidr in v){
    let parts=split(cidr,"/"),family=ip.ip_family(cidr),bits=int(parts[1]);
    if(counts[family]||subnetOfCidr(cidr)==cidr||
       (family==4?(bits<8||bits>30):(bits<64||bits>126)))return fail("Укажите адрес сервера внутри подсети. Допускается по одному адресу IPv4 и IPv6.");
    for(let other in items(c,"server")){
     if(other[".name"]==id)continue;
     for(let pool in listOf(other.tunnel_address))
      if(ip.prefix_contains(cidr,split(pool,"/")[0])||ip.prefix_contains(pool,parts[0]))return fail("Подсеть пересекается с другим VPN-сервером.");
    }
    let lan=cmd("ifstatus lan");
    for(let a in (family==4?lan?.["ipv4-address"]:lan?.["ipv6-address"])||[]){
     if(ip.prefix_contains(cidr,a.address)||ip.prefix_contains(a.address+"/"+a.mask,parts[0]))return fail("Подсеть пересекается с локальной сетью роутера.");
    }
    counts[family]=1;
   }
   if(!counts[4])return fail("Нужен IPv4-адрес туннеля.");
  }
 }else{
  if(s.protocol!="tailscale")return vpnEditor(id);
  if(key=="tailscale_auth_key"){
   if(mode=="run"&&!api("deleteMessage",{chat_id:owner,message_id:specialMessageId})?.ok)
    return fail("Не удалось удалить сообщение с ключом. Удалите его вручную. Ключ не сохранён.");
   if(!match(v,/^tskey-auth-[a-zA-Z0-9_-]{10,180}$/))return fail("Нужен ключ авторизации Tailscale.");
  }else if(key=="tailscale_hostname"){
   if(!match(v,/^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$/))return fail("Введите имя узла до 63 символов.");
  }else if(key=="tailscale_control_url"&&!hostOf(v+"/"))return fail("Введите HTTPS-адрес сервера управления.");
 }
 if(!c.set("forkop",id,key,v)||!c.commit("forkop"))die("server field");
 return s.protocol=="tailscale"?tailscaleCard(id):tunnelCard(id);
}
function buildTunnelProfile(s,v){
 let host=s.public_host||s.listen;
 if(!host||host=="::"||host=="0.0.0.0"||!s.listen_port)return null;
 if(!require("core.ip").valid_ip(host)&&!match(host,/^[a-zA-Z0-9.-]+$/))return null;
 let name=replace((v.name||"forkop"),/[^a-zA-Z0-9._-]/g,"-");
 if(s.protocol=="openvpn"){
  if(!s.openvpn_certificate||!s.openvpn_tls_crypt_key||!v.openvpn_certificate||!v.openvpn_key)return null;
  let net=s.openvpn_network=="tcp"?"tcp":"udp",lines=["client","dev tun","proto "+net,"remote "+host+" "+s.listen_port,"nobind","persist-tun","remote-cert-tls server"];
  if(net=="udp")push(lines,"explicit-exit-notify");
  if(s.tunnel_all_traffic!="0")push(lines,"ignore-unknown-option block-outside-dns");
  push(lines,"verb 3","<ca>",trim(s.openvpn_certificate),"</ca>","<cert>",trim(v.openvpn_certificate),"</cert>","<key>",trim(v.openvpn_key),"</key>",
   "<tls-crypt>",trim(s.openvpn_tls_crypt_key),"</tls-crypt>","");
  return {name:substr(name,0,45)+".ovpn",data:join("\n",lines)};
 }
 let addresses=listOf(v.wireguard_address),pools=listOf(s.tunnel_address),ip=require("core.ip");
 if(!s.wireguard_public_key||!v.wireguard_private_key||!v.wireguard_pre_shared_key||!length(pools)||length(pools)!=length(addresses))return null;
 if(length(filter(pools,pool=>!length(filter(addresses,a=>ip.prefix_contains(pool,split(a,"/")[0]))))))return null;
 let allowed=s.tunnel_all_traffic=="0"?[...listOf(s.tunnel_routes),...map(pools,subnetOfCidr)]:["0.0.0.0/0","::/0"];
 let amnezia=s.protocol=="amneziawg";
 let lines=["[Interface]","PrivateKey = "+v.wireguard_private_key,"Address = "+join(", ",addresses),"DNS = "+join(", ",map(pools,x=>split(x,"/")[0]))];
 if(amnezia)push(lines,"MTU = 1280",...awgParameters(s));
 push(lines,"","[Peer]","PublicKey = "+s.wireguard_public_key,"PresharedKey = "+v.wireguard_pre_shared_key,
  "AllowedIPs = "+join(", ",allowed),"Endpoint = "+(index(host,":")>=0?"["+host+"]":host)+":"+s.listen_port,
  "PersistentKeepalive = "+(amnezia?"25-35":"25"),"");
 return {name:substr(name,0,15)+".conf",data:join("\n",lines)};
}
function issuedProfile(id,clientId,qr){
 let c=uci.cursor(),s=c.get_all("forkop",id),client=clientScope(c,id,clientId);
 let file=client&&isTunnel(s)&&s.enabled!="0"&&(!qr||s.protocol!="openvpn")?buildTunnelProfile(s,client):null;
 if(!file)return clientList(id,"Профиль появится после включения сервера и применения настроек. Укажите адрес подключения и проверьте статус сервера.");
 if(qr)return clientList(id,length(file.data)<=2900&&sendQr(file.data)?"QR-код профиля отправлен.":"Не удалось создать или отправить QR-код профиля.");
 let path=tmp+"client-profile";
 let result;
 try{
  write(path,file.data);
  result=cmd("curl -s --proto '=https' --connect-timeout 5 --max-time 25 --config "+transport+"curl-sendDocument"+
   " --form 'chat_id="+owner+"' --form 'document=@"+path+";filename="+file.name+"'");
 }catch(e){result=null;}
 fs.unlink(path);
 return clientList(id,result?.ok?"Профиль отправлен в этот чат.":"Telegram не подтвердил отправку профиля.");
}

function monitorCard(page){
 let answer=cmd("forkop clash_api GET /connections"),data=parse(answer?.body),all=data?.connections||[];
 let offset=int(page||0),rows=[],lines=[traffic(),"\nАктивных соединений: "+length(all)];
 if(offset<0||offset>=length(all))offset=0;
 for(let v in slice(all,offset,offset+8)){
  let m=v.metadata||{},address=m.host||m.destinationIP||"—";
  if(!match(address,/^[a-zA-Z0-9.:_-]+$/))address="—";
  push(lines,label(address,60)+" · "+(m.network||"—")+" · ↑ "+dashSize(v.upload)+" ↓ "+dashSize(v.download));
 }
 let nav=[];
 if(offset>0)push(nav,button("‹ Назад","connections:"+(offset-8)));
 if(offset+8<length(all))push(nav,button("Далее ›","connections:"+(offset+8)));
 if(length(nav))push(rows,nav);
 push(rows,[button("Обновить","connections:"+offset)], ...originalUrlRows,back());
 return card("Мониторинг",join("\n",lines),rows);
}
function diagnostics(){
 let svc=cmd("forkop check_service"),servers=cmd("forkop check_servers");
 let text=status()+"\n\n"+dns()+"\n\n"+routes()+"\n\nКонфликты служб: "+(svc?length(svc.conflicts||[]):"нет данных")+"\nПроверка слушателей: "+(servers?length(servers.items||[]):"нет данных");
 return card("Диагностика",text,[[button("Запустить проверку снова","diagnostics"),button("Скачать отчёт","diagfile")],[button("‹ Статус","status")],...originalUrlRows,back()]);
}
function journal(level){
 let allowedLevels={all:"Все",warn:"Предупреждения",error:"Ошибки"};
 if(!allowedLevels[level])level="all";
 return card("Логи · "+allowedLevels[level],logs(level),[
  [button("Все","journal:all"),button("Предупреждения","journal:warn"),button("Ошибки","journal:error")],
  [button("Обновить","journal:"+level)],...originalUrlRows,back()]);
}
function componentsCard(){
 let s=cmd("forkop get_system_info"),f=cmd("forkop check_service")?.core,features=cmd("forkop get_core_features");
 return card("Компоненты","Forkop "+(s?.forkop_version||"—")+"\nLuCI "+(s?.luci_app_version||"—")+"\nOpenWrt "+(s?.openwrt_version||"—")+
  "\nsing-box "+(s?.sing_box_version||"—")+" · "+(s?.sing_box_variant||"—")+(f?.outdated?"\nТребуется обновление ядра.":"")+
  "\nПоддерживаемые типы: "+(join(", ",slice(keys(features?.types?.inbound||{}),0,30))||"нет данных"),
  [[button("Обновить сведения","components"),button("Ход операции","componentjob")],[button("Обновить Forkop","componentinstall:update"),button("Вариант ядра","componentvariants")],
   [button("Резервная копия и импорт","configbackup")],[button("Удалить Forkop","componentremove","danger")],...originalUrlRows,back()]);
}

function extraView(action){
 let parts=split(action,":"),op=parts[0],id=parts[1];
 if(op=="settings"||op=="cfg")return settingsCard(id);
 if(op=="config")return settingPrompt(id);
 if(op=="cfgset")return setConfig(id,null,parts[2]);
 if(op=="vpn")return vpnCard();
 if(op=="vpnedit")return vpnEditor(id);
 if(op=="vpntoggle")return setVpn(id,"enabled");
 if(op=="vpnnew"){
  let rows=[];
  for(let key,title in managedProtocols)if(coreSupportsServer(key))push(rows,[button(title,"vpncreate:"+key)]);
  push(rows,...originalUrlRows,[button("‹ VPN-сервер","vpn")]);
  return card("Добавить сервер","Выберите протокол. Новый сервер будет выключен до настройки.",rows);
 }
 if(op=="vpncreate")return newVpn(cursor(),id);
 if(op=="vpnauto"){
  let c=cursor(),s=c.get_all("forkop",id),key=parts[2];
  if(s?.[".type"]!="server")return vpnCard();
  if(key=="listen_port"&&managedProtocols[s.protocol]&&index(["tailscale","json_inbound"],s.protocol)<0){
   let port=freeServerPort(c);
   return port?setVpn(id,key,port):vpnEditor(id,"Свободный порт не найден.");
  }
  if(key=="tls_server_name"&&index(["tls","reality"],s.security)>=0){
   let domains=filter(vpnServerDomains,v=>v!=s.tls_server_name);
   return setVpn(id,key,domains[ord(serverRandom(1),0)%length(domains)]);
  }
  if(key=="reality_short_id"&&s.security=="reality")return setVpn(id,key,randomHex(4));
  return vpnEditor(id);
 }
 if(op=="vpntext"||op=="vpnname"||op=="vpnport"){
  let server=cursor().get_all("forkop",id);
  if(server?.[".type"]!="server")return vpnCard();
  let key=op=="vpnname"?"label":op=="vpnport"?"listen_port":parts[2];
  if(!vpnTextFields[key])return vpnEditor(id);
  editing={vpnId:id,vpnKey:key,until:time()+180};
  let current=index(["tls_certificate","tls_key"],key)>=0?(server[key]?"задано":"не задано"):(server[key]||"—");
  let rows=[],auto={listen_port:"Подобрать свободный порт",tls_server_name:"Подобрать домен",reality_short_id:"Сгенерировать"};
  if(auto[key])push(rows,[button(auto[key],"vpnauto:"+id+":"+key)]);
  push(rows,vpnReturn(id));
  return card(vpnTextFields[key],"Сейчас: "+current+"\nПришлите новое значение.",rows);
 }
 if(op=="vpnclients")return clientList(id);
 if(op=="client")return clientCard(id,parts[2]);
 if(op=="clientroute"||op=="clientmode"){
  let c=cursor(),client=clientScope(c,id,parts[2]);
  if(!client)return clientList(id);
  let ref=id+":"+client[".name"],mode=parts[3],rows=[];
  if(op=="clientmode"){
   let section=parts[4],target=section?c.get_all("forkop",section):null;
   if(index(["inherit","rules","direct","section"],mode)<0||(mode=="section"&&(target?.action!="connection"||target.enabled=="0")))return clientCard(id,parts[2]);
   if(!c.set("forkop",client[".name"],"routing_override",mode=="inherit"?"0":"1"))die("client route");
   if(mode!="inherit"&&!c.set("forkop",client[".name"],"routing_mode",mode))die("client route");
   if(mode=="section"&&!c.set("forkop",client[".name"],"routing_section",section))die("client route");
   if(!c.commit("forkop"))die("client route");
   return clientCard(id,parts[2]);
  }
  for(let pair in [["inherit","Как на сервере"],["rules","По правилам"],["direct","Напрямую"]])
   push(rows,[button(pair[1],"clientmode:"+ref+":"+pair[0])]);
  for(let sec in slice(filter(secList(c),v=>v.enabled!="0"&&v.action=="connection"),0,12)){
   let callback="clientmode:"+ref+":section:"+sec[".name"];
   push(rows,[button("Через "+label(sec.label),callback)]);
  }
  push(rows,[button("‹ Клиент","client:"+ref)]);
  return card("Маршрутизация клиента","Сейчас: "+(client.routing_override=="1"?client.routing_mode:"как на сервере"),rows);
 }

 if(op=="clientnew"){
  let server=cursor().get_all("forkop",id);
  if(!managedProtocols[server?.protocol])return clientList(id,"Для этого протокола используйте форму LuCI.");
  editing={clientServer:id,until:time()+180};
  return card("Добавить клиента","Пришлите логин латиницей. Учётные данные бот сгенерирует на роутере.",[[button("‹ Клиенты","vpnclients:"+id)]]);
 }
 if(op=="tunnel")return tunnelCard(id);
 if(op=="tailcfg")return tailscaleCard(id);
 if(op=="vpnspecial"){
  let s=cursor().get_all("forkop",id),key=parts[2];
  if(s?.[".type"]!="server"||!specialFields[key])return vpnEditor(id);
  editing={specialId:id,specialKey:key,until:time()+180};
  let text={
   tunnel_address:"Пришлите адрес сервера и префикс, например 10.8.0.1/24. Можно добавить один IPv6-адрес.",
   tunnel_routes:"Пришлите подсети через пробел.",
   tailscale_advertise_routes:"Пришлите подсети через пробел. Маршруты могут потребовать подтверждения в Tailscale.",
   tailscale_auth_key:"Пришлите ключ tskey-auth. Он пройдёт через Telegram. Бот попробует удалить сообщение.",
   tailscale_hostname:"Пришлите новое имя узла.",
   tailscale_control_url:"Пришлите HTTPS-адрес сервера управления.",
   amnezia_config:"Пришлите параметры в формате ключ=значение, по одному на строку. Имена в нижнем регистре, например jc=4."
  }[key];
  return card(specialFields[key],text,[vpnReturn(id)]);
 }
 if(op=="vpnswitch"||op=="ovpnnet"){
  let c=cursor(),v=c.get_all("forkop",id),key=parts[2],value;
  if(op=="ovpnnet"){
   if(v?.protocol!="openvpn"||index(["udp","tcp"],key)<0)return vpnEditor(id);
   value=key;key="openvpn_network";
  }else{
   if(!(key=="tunnel_all_traffic"&&isTunnel(v))&&!(key=="tailscale_ephemeral"&&v?.protocol=="tailscale"))return vpnEditor(id);
   value=(v[key]||(key=="tunnel_all_traffic"?"1":"0"))=="1"?"0":"1";
  }
  if(!c.set("forkop",id,key,value)||!c.commit("forkop"))die("server");
  return v.protocol=="tailscale"?tailscaleCard(id):tunnelCard(id);
 }
 if(op=="vpnsecurity"||op=="vpntransport"||op=="vpnrouting")return vpnOptions(id,substr(op,3));
 if(op=="vpnsec"){
  let c=cursor(),v=c.get_all("forkop",id),mode=parts[2],modes={mixed:["none"],vless:["none","tls","reality"],vmess:["none","tls"],shadowsocks:["none"]};
  if(v?.[".type"]!="server"||!managedProtocols[v.protocol]||index(modes[v.protocol]||["tls"],mode)<0)return vpnCard();
  if(mode=="tls"&&!v.tls_certificate_source)c.set("forkop",id,"tls_certificate_source","custom");
  if(!c.set("forkop",id,"security",mode)||!c.commit("forkop"))die("security");
  return vpnOptions(id,"security");
 }
 if(op=="vpntrans"){
  if(index(["tcp","ws","grpc","http","httpupgrade","xhttp"],parts[2])<0)return vpnEditor(id);
  return setVpn(id,"transport",parts[2]);
 }
 if(op=="vpnxhttp"){
  if(index(["auto","packet-up","stream-up","stream-one"],parts[2])<0)return vpnEditor(id);
  return setVpn(id,"transport_xhttp_mode",parts[2]);
 }
 if(op=="vpnroute"){
  if(index(["direct","rules"],parts[2])<0)return vpnEditor(id);
  return setVpn(id,"routing_mode",parts[2]);
 }
 if(op=="vpnrsec"){
  let c=cursor(),target=c.get_all("forkop",parts[2]);
  if(target?.[".type"]!="section"||target.action!="connection"||target.enabled=="0"||c.get("forkop",id)!="server")return vpnEditor(id);
  if(!c.set("forkop",id,"routing_mode","section")||!c.set("forkop",id,"routing_section",parts[2])||!c.commit("forkop"))die("routing");
  return vpnEditor(id,"Маршрутизация изменена в черновике.");
 }
 if(index(["vpnwan","vpndel","vpnkeys","clientshow","clientdel","clientprofile","awggen"],op)>=0){
  let c=cursor(),v=c.get_all("forkop",id);
  if(v?.[".type"]!="server")return vpnCard();
  if((op=="clientshow"||op=="clientdel"||op=="clientprofile")&&!clientScope(c,id,parts[2]))return clientList(id);
  let prompts={
   vpnwan:v.open_firewall=="0"?"Разрешить доступ к порту сервера с WAN после применения черновика?":"Закрыть доступ с WAN после применения черновика?",
   vpndel:"Удалить сервер и всех его клиентов из черновика?",
   vpnkeys:"Создать новые ключи Reality? После применения прежние профили Reality потребуется обновить.",
   clientshow:"Показать данные подключения в личном чате? Для серверов с паролем или UUID это секретные данные.",
   clientdel:"Удалить клиента из черновика?",
   clientprofile:"Отправить файл с закрытым ключом клиента в этот личный чат?",
   awggen:"Создать новый набор базовых параметров AmneziaWG? После применения обновите профили клиентов."
  };
  return ask({vpnAction:op,id,clientId:parts[2]},prompts[op]);
 }
 if(op=="status"){
  let svc=cmd("forkop get_ui_state")?.service?.forkop;
  return card("📡 Статус",status()+"\nАвтозапуск: "+(svc?.enabled?"включён":"выключен"),[
   [button("🔎 Диагностика","diagnostics"),button("DNS","dns")],
   [button("Маршрутизация","routes"),button("↻ Обновить","status")],
   [button(svc?.running?"Остановить Forkop":"Запустить Forkop",svc?.running?"service:stop":"service:start")],
   [button("Перезапустить Forkop","service:restart")],
   [button("Перечитать настройки","service:reload")],
   [button(svc?.enabled?"Выключить автозапуск":"Включить автозапуск",svc?.enabled?"service:disable":"service:enable")],
   [button("⏻ Перезагрузить роутер","rebootAsk","danger")],...originalUrlRows,back()]);
 }
 if(op=="diagnostics")return diagnostics();
 if(op=="dns"||op=="routes")return card(op=="dns"?"DNS":"Маршрутизация",op=="dns"?dns():routes(),[[button("Повторить",op),button("‹ Статус","status")],back()]);
 if(op=="restart")return ask({service:"restart"},"Перезапустить Forkop? На время запуска VPN может прерваться.");
 if(op=="monitor"||op=="connections")return monitorCard(id);
 if(op=="logs"||op=="journal")return journal(id);
 if(op=="components")return componentsCard();
 return home();
}
function performVpn(a){
 let id=a.id,c=cursor(),s=c.get_all("forkop",id);
 if(s?.[".type"]!="server")return vpnCard();
 if(a.vpnAction=="vpnwan")return setVpn(id,"open_firewall",s.open_firewall=="0"?"1":"0");
 if(a.vpnAction=="vpndel"){
  for(let client in childrenOfServer(c,id))if(!c.delete("forkop",client[".name"]))die("client");
  if(!c.delete("forkop",id)||!c.commit("forkop"))die("server");
  return vpnCard("Сервер удалён из черновика.");
 }
 if(a.vpnAction=="vpnkeys"){
  if(s.protocol!="vless"||s.security!="reality")return vpnEditor(id);
  let key=cmd("forkop generate_reality_keypair"),shortId=replace(substr(trim(fs.readfile("/proc/sys/kernel/random/uuid")||""),0,8),/-/g,"");
  if(!key?.success||!key.private_key||!key.public_key||length(shortId)!=8)return vpnEditor(id,"Не удалось создать ключи.");
  if(!c.set("forkop",id,"reality_private_key",key.private_key)||!c.set("forkop",id,"reality_public_key",key.public_key)||
     !c.set("forkop",id,"reality_short_id",[shortId])||!c.commit("forkop"))die("reality");
  return vpnEditor(id,"Ключи Reality созданы в черновике.");
 }
 if(a.vpnAction=="awggen"){
  if(s.protocol!="amneziawg")return vpnEditor(id);
  let seed=serverRandom(8),r=i=>ord(seed,i),min=40+r(0)%50;
  let fields={jc:3+r(1)%4,jmin:min,jmax:min+50+r(2)%150,s1:20+r(3)%30,s2:100+r(4)%30,
   h1:5+r(5),h2:300+r(6),h3:600+r(7),h4:900+r(0)};
  let text=join("\n",map(keys(fields),k=>k+"="+fields[k]));
  if(!setAwg(c,s,text))return vpnEditor(id,"Не удалось подобрать параметры.");
  return tunnelCard(id);
 }
 if(a.vpnAction=="clientprofile")return mode=="run"?issuedProfile(id,a.clientId):clientList(id);
 let v=clientScope(c,id,a.clientId);
 if(!v)return clientList(id);
 if(a.vpnAction=="clientshow")return showClient(id,a.clientId);
 if(a.vpnAction=="clientdel"){
  if(!c.delete("forkop",a.clientId)||!c.commit("forkop"))die("client delete");
  return clientList(id,"Клиент удалён из черновика.");
 }
 return vpnEditor(id);
}
let groupFields={
 name:"Имя",testing_url:"URL проверки",health_check_url:"URL проверки",
 check_interval:"Интервал проверки",health_check_interval:"Интервал проверки",
 idle_timeout:"Тайм-аут простоя",expected_status:"Ожидаемый HTTP-статус",
 tolerance:"Допуск, мс",health_check_timeout:"Тайм-аут проверки",
 attempt_timeout:"Тайм-аут соединения",order:"Приоритет",
 include_regex:"Регулярное выражение для включения",exclude_regex:"Регулярное выражение для исключения",
 include_groups:"Группы URLTest",include_outbounds:"Включить узлы по имени",exclude_outbounds:"Исключить узлы по имени"
};
let groupForms={
 urltest:["name","testing_url","check_interval","expected_status","tolerance","idle_timeout","include_regex","exclude_regex","include_outbounds","exclude_outbounds"],
 fallback_group:["name","health_check_url","health_check_interval","expected_status","health_check_timeout","attempt_timeout","idle_timeout"],
 fallback_level:["name","order","include_regex","exclude_regex","include_groups","include_outbounds","exclude_outbounds"]
};
function ruleRefName(x){
 let m=match(x,/^https?:\/\/([^\/?#]+)/i);
 return m?label(m[1],40):label(split(x,"/")[-1]||"Локальный файл",40);
}
let ruleModePicker=null;
function ruleSetCard(c,v,note){
 let id=v[".name"],rows=[],lines=[],entries=[];
 ruleModePicker={id,seq:""+seq,until:time()+180,entries};
 if(note)push(lines,note);
 for(let option in ["rule_set","rule_set_with_subnets"]){
  let subnet=option=="rule_set_with_subnets",refs=listOf(v[option]);
  for(let i=0;i<length(refs);i++){
   let x=refs[i],name=ruleRefName(x);
   push(lines,(subnet?"С подсетями: ":"")+name);
   let row=[button("Убрать "+name,"rulesdel:"+id+":"+(subnet?"s":"r")+":"+i)];
   if(v.action!="dns"){
    push(row,button(subnet?"Без подсетей":"Включить подсети","rulesmode:"+seq+":"+length(entries)));
    push(entries,{option,value:x});
   }
   push(rows,row);
  }
 }
 push(rows,[button("＋ Набор правил","rulesadd:"+id+":r")]);
 if(v.action!="dns")push(rows,[button("＋ Набор с подсетями","rulesadd:"+id+":s")]);
 push(rows,[button("‹ Условия","cond:"+id)]);
 return card("Наборы правил",join("\n",lines)||"Наборы правил не добавлены.",rows);
}
function changeRuleMode(token,position){
 let p=ruleModePicker,item=p?.seq==token&&time()<p.until&&match(position||"",/^[0-9]+$/)?p.entries[int(position)]:null;
 if(!item)return sections("Список наборов устарел. Откройте его заново.");
 let c=cursor(),v=c.get_all("forkop",p.id),to=item.option=="rule_set"?"rule_set_with_subnets":"rule_set";
 if(v?.[".type"]!="section"||v.action=="dns")return sections();
 let original=listOf(v[item.option]),remaining=filter(original,x=>x!=item.value),target=listOf(v[to]);
 if(length(original)==length(remaining))return ruleSetCard(c,v,"Режим уже изменён. Проверьте набор.");
 if(index(target,item.value)<0&&!c.set("forkop",p.id,to,[...target,item.value]))die("rule mode destination");
 if(length(remaining)){if(!c.set("forkop",p.id,item.option,remaining))die("rule mode source");}
 else c.delete("forkop",p.id,item.option);
 if(!c.commit("forkop"))die("rule mode commit");
 let next=cursor();return ruleSetCard(next,next.get_all("forkop",p.id),"Режим набора изменён в черновике.");
}
function addRuleReference(input,m){
 let c=cursor(),v=c.get_all("forkop",input.id);
 if(v?.[".type"]!="section")return sections();
 let value=trim(m.text||""),fail=t=>ruleSetCard(c,v,t);
 let local=match(value,/^\/[a-zA-Z0-9._\/-]+\.(json|srs|txt)$/)&&index(value,"..")<0&&fs.stat(value)?.type=="file";
 let remote=hostOf(replace(value,/^http:\/\//,"https://"))&&match(value,/^https?:\/\/[^[:space:]<>]+$/)&&
  !match(split(value,/[?#]/)[0],/\.ya?ml$/i);
 if(!local&&!remote)return fail("Нужна ссылка HTTP(S) или абсолютный путь к существующему файлу .json, .srs или .txt на роутере.");
 if(remote&&mode=="run"&&!api("deleteMessage",{chat_id:owner,message_id:m.message_id})?.ok)
  return fail("Не удалось удалить сообщение со ссылкой. Удалите его вручную. Набор не добавлен.");
 if(index([...listOf(v.rule_set),...listOf(v.rule_set_with_subnets)],value)>=0)return fail("Этот набор уже добавлен.");
 let option=input.kind=="s"&&v.action!="dns"?"rule_set_with_subnets":"rule_set";
 if(!c.set("forkop",input.id,option,[...listOf(v[option]),value])||!c.commit("forkop"))die("rule set");
 return ruleSetCard(cursor(),cursor().get_all("forkop",input.id),"Добавлено в черновик.");
}
function groupList(c,v,note){
 let id=v[".name"],rows=[],lines=[];
 if(note)push(lines,note);
 for(let pair in [["urltest","URLTest"],["fallback_group","Fallback"]]){
  let groups=filter(items(c,pair[0]),x=>x.section==id);
  for(let g in slice(groups,0,20))push(rows,[button(pair[1]+" · "+label(g.name||g[".name"],30),"gval:"+g[".name"])]);
 }
 push(rows,[button("＋ URLTest","gadd:"+id+":u"),button("＋ Fallback","gadd:"+id+":f")],[button("‹ Маршрут","edit:"+id)]);
 return card("URLTest и Fallback",join("\n",lines)||"URLTest выбирает узел по задержке. Fallback проверяет группы по приоритету.",rows);
}
function parentGroup(c,g){
 return g?.[".type"]=="fallback_level"?c.get_all("forkop",g.group):null;
}
function groupOwner(c,g){
 let owner=parentGroup(c,g)||g;
 let v=owner?.section?c.get_all("forkop",owner.section):null;
 return v?.[".type"]=="section"&&v.action=="connection"?v:null;
}
function groupCard(c,g,note){
 let kind=g?.[".type"],owner=groupOwner(c,g);
 if(!groupForms[kind]||!owner)return sections("Группа недоступна.");
 let id=g[".name"],lines=[],rows=[];
 if(note)push(lines,note,"");
 for(let key in groupForms[kind]){
  if(kind=="fallback_level"&&g.server_filter_mode=="direct"&&index(["name","order"],key)<0)continue;
  let value=join(", ",listOf(g[key]));
  if(key=="testing_url"||key=="health_check_url")value=value?ruleRefName(value):"";
  push(lines,groupFields[key]+": "+(value?label(value,55):"—"));
  push(rows,[button(groupFields[key],"gf:"+id+":"+key)]);
 }
 if(kind!="fallback_group"){
  let modeNames={all:"Все узлы",include:"Только выбранные",exclude:"Кроме выбранных",direct:"Напрямую"};
  let choices=kind=="fallback_level"?["all","include","exclude","direct"]:["all","include","exclude"];
  push(lines,"Фильтр: "+(modeNames[g.server_filter_mode]||"Все узлы"));
  for(let m in choices)push(rows,[button((g.server_filter_mode==m?"✓ ":"")+modeNames[m],"gm:"+id+":"+m)]);
  if(g.server_filter_mode!="direct")push(rows,[button("Исключить протоколы","excludetypes:"+id)]);
 }
 if(kind=="fallback_group"){
  for(let level in slice(filter(items(c,"fallback_level"),x=>x.group==id),0,16))
   push(rows,[button("Уровень "+(level.order||"0")+" · "+label(level.name||level[".name"]),"gval:"+level[".name"])]);
  push(rows,[button("＋ Уровень приоритета","gadd:"+id+":l")]);
 }
 if(kind!="fallback_level")
  push(rows,[button(g.interrupt_exist_connections=="1"?"✓ Прерывать соединения":"○ Прерывать соединения","gtoggle:"+id)]);
 push(rows,[button("Удалить","gdel:"+id)]);
 push(rows,[button("‹ Назад",kind=="fallback_level"?"gval:"+g.group:"group:"+owner[".name"])]);
 return card((kind=="urltest"?"URLTest":kind=="fallback_group"?"Fallback":"Уровень Fallback")+" · "+(g.name||id),join("\n",lines),rows);
}
function addGroup(c,target,kind){
 let level=kind=="l",parent=level?c.get_all("forkop",target):null;
 let owner=level?groupOwner(c,parent):c.get_all("forkop",target);
 if(owner?.[".type"]!="section"||owner.action!="connection"||(level&&parent?.[".type"]!="fallback_group"))return sections();
 let typeName=level?"fallback_level":kind=="u"?"urltest":"fallback_group",id="grp_tg"+seq;
 let opts={name:(kind=="u"?"URLTest ":level?"Уровень ":"Fallback ")+seq};
 const checkUrl="https://www.gstatic.com/generate_204";
 if(kind=="u")opts={...opts,section:target,testing_url:checkUrl,check_interval:"3m",tolerance:"50",expected_status:"*",idle_timeout:"30m",server_filter_mode:"all"};
 else if(kind=="f")opts={...opts,section:target,health_check_url:checkUrl,health_check_interval:"5m",health_check_timeout:"5s",attempt_timeout:"5s",expected_status:"*",idle_timeout:"5m"};
 else {
  let levels=filter(items(c,"fallback_level"),x=>x.group==target),order=0;
  for(let item in levels)order=max(order,int(item.order||0));
  opts={...opts,group:target,order:""+(order+10),server_filter_mode:"all"};
 }
 if(c.get("forkop",id)||!c.set("forkop",id,typeName))die("group");
 for(let k,val in opts)if(!c.set("forkop",id,k,val))die("group field");
 if(kind=="f"){
  let child=id+"_a";
  if(!c.set("forkop",child,"fallback_level")||!c.set("forkop",child,"group",id)||
     !c.set("forkop",child,"name","Основные узлы")||!c.set("forkop",child,"order","0")||
     !c.set("forkop",child,"server_filter_mode","all"))die("first group level");
 }
 if(!c.commit("forkop"))die("commit group");
 return groupCard(cursor(),cursor().get_all("forkop",id),"Создано в черновике.");
}
function groupsReferencing(c,g){
 let refs=[];
 if(g[".type"]=="urltest")
  refs=filter(items(c,"fallback_level"),v=>parentGroup(c,v)?.section==g.section&&index(listOf(v.include_groups),g.name)>=0);
 return refs;
}
function setGroupField(input,text){
 let c=cursor(),g=c.get_all("forkop",input.id),v=groupOwner(c,g),key=input.key;
 if(!v||index(groupForms[g[".type"]]||[],key)<0)return sections();
 let fail=t=>groupCard(c,g,t),value=text,good=false;
 if(key=="name"){
  good=length(text)>0&&length(text)<=64&&!match(text,/[[:cntrl:]\/]/)&&
   !length(filter(items(c,null),x=>x[".name"]!=input.id&&(g.group?x.group==g.group:x.section==g.section)&&(x.name==text||x.tag==text)));
  if(text!=g.name&&length(groupsReferencing(c,g)))return fail("Группа используется в Fallback. Сначала уберите ссылку на неё.");
 }else if(key=="testing_url"||key=="health_check_url")good=!!hostOf(text);
 else if(index(["check_interval","health_check_interval","idle_timeout","health_check_timeout","attempt_timeout"],key)>=0){
  good=!!match(text,/^[0-9]{1,6}(ms|s|m|h)$/)&&int(text)>0;
  if(good&&index(["check_interval","health_check_interval","idle_timeout"],key)>=0){
   let candidate={...g};candidate[key]=text;
   let seconds=require("core.common").duration_to_seconds,interval=candidate.check_interval||candidate.health_check_interval||"3m";
   if(seconds(interval)>seconds(candidate.idle_timeout||"30m"))return fail("Интервал проверки должен быть не больше тайм-аута простоя.");
  }
 }else if(key=="expected_status")good=!!match(text,/^(\*|[1-5][0-9]{2}(-[1-5][0-9]{2})?(\/[1-5][0-9]{2}(-[1-5][0-9]{2})?)*)$/)&&length(text)<120;
 else if(key=="order"||key=="tolerance")good=!!match(text,/^[0-9]{1,5}$/)&&int(text)<=65535;
 else if(key=="include_regex"||key=="exclude_regex"){
  if(length(text)<240)try{require("singbox.urltest").compile(text);good=true;}catch(e){}
 }else{
  value=filter(map(split(text,"\n"),x=>trim(x)),x=>length(x)>0);
  good=length(value)>0&&length(value)<=30&&!length(filter(value,x=>length(x)>120||match(x,/[[:cntrl:]]/)));
  if(key=="include_groups"){
   let names=map(filter(items(c,"urltest"),x=>x.section==v[".name"]),x=>x.name);
   good=good&&!length(filter(value,x=>index(names,x)<0));
  }
 }
 if(!good)return fail("Проверьте значение. Поле не изменено.");
 if(!c.set("forkop",input.id,key,value)||!c.commit("forkop"))die("group config");
 return groupCard(cursor(),cursor().get_all("forkop",input.id),"Поле изменено в черновике.");
}
function advancedSection(k,confirmed){
 let parts=split(k,":"),op=parts[0],id=parts[1],arg=parts[2];
 let c=cursor(),v=c.get_all("forkop",id);
 if(op=="group"&&v?.[".type"]=="section"&&v.action=="connection")return groupList(c,v);
 if(op=="rulesets"||op=="rulesadd"||op=="rulesdel"){
  if(v?.[".type"]!="section")return sections();
  if(op=="rulesets")return ruleSetCard(c,v);
  if(op=="rulesadd"){
   editing={ruleInput:{id,kind:arg},until:time()+180};
   return card("Добавить набор правил","Пришлите ссылку HTTP(S) или абсолютный путь к файлу на роутере.",[[button("Отмена","rulesets:"+id)]]);
  }
  let key=arg=="s"?"rule_set_with_subnets":"rule_set",a=listOf(v[key]),i=int(parts[3]);
  if(!a[i])return ruleSetCard(c,v,"Запись не найдена.");
  if(!confirmed)return ask({sectionJob:k},"Убрать этот набор правил из черновика?");
  let values=filter(a,(x,j)=>j!=i),candidate={...v};candidate[key]=values;
  if(!hasRules(candidate)&&!length(listOf(candidate.rule_set_with_subnets))&&candidate.enabled!="0")return ruleSetCard(c,v,"У активной секции должно остаться условие.");
  if(length(values)){if(!c.set("forkop",id,key,values))die("rules");}
  else c.delete("forkop",id,key);
  if(!c.commit("forkop"))die("rules commit");
  return ruleSetCard(cursor(),cursor().get_all("forkop",id),"Удалено из черновика.");
 }
 if(op=="gadd"&&index(["u","f","l"],arg)>=0)return addGroup(c,id,arg);
 let kind=v?.[".type"],owner=groupOwner(c,v);
 if(!owner||!groupForms[kind])return sections();
 if(op=="gval")return groupCard(c,v);
 if(op=="gf"&&index(groupForms[kind],arg)>=0){
  editing={groupInput:{id,key:arg},until:time()+180};
  let message="Пришлите новое значение.";
  if(arg=="include_groups")message+="\nКаждую группу URLTest укажите отдельной строкой.\nДоступны: "+join(", ",map(filter(items(c,"urltest"),x=>x.section==owner[".name"]),x=>x.name));
  return card(groupFields[arg],message,[[button("Отмена","gval:"+id)]]);
 }
 if(op=="gm"&&kind!="fallback_group"&&index(kind=="fallback_level"?["all","include","exclude","direct"]:["all","include","exclude"],arg)>=0){
  if(!c.set("forkop",id,"server_filter_mode",arg)||!c.commit("forkop"))die("filter");
  return groupCard(cursor(),cursor().get_all("forkop",id));
 }
 if(op=="gtoggle"&&kind!="fallback_level"){
  if(!c.set("forkop",id,"interrupt_exist_connections",v.interrupt_exist_connections=="1"?"0":"1")||!c.commit("forkop"))die("interrupt");
  return groupCard(cursor(),cursor().get_all("forkop",id));
 }
 if(op=="gdel"){
  if(!confirmed)return ask({sectionJob:k},"Удалить группу из черновика?");
  if(length(groupsReferencing(c,v)))return groupCard(c,v,"Группа используется в Fallback.");
  if(kind=="fallback_level"&&length(filter(items(c,"fallback_level"),x=>x.group==v.group))==1)
   return groupCard(c,v,"В Fallback должен остаться хотя бы один уровень.");
  for(let child in filter(items(c,"fallback_level"),x=>x.group==id))if(!c.delete("forkop",child[".name"]))die("group child");
  if(!c.delete("forkop",id)||!c.commit("forkop"))die("group delete");
  return kind=="fallback_level"?groupCard(cursor(),cursor().get_all("forkop",v.group)):groupList(cursor(),owner,"Удалено из черновика.");
 }
 return groupCard(c,v);
}

let historyFile=tmp+"connections-closed.json",historyNext=0;
let monitorTerm="",monitorSource="",monitorRoute="",monitorFacet=null,closeJob=null;
let monitorSort={key:"time",descending:true},monitorFollow=null;
let journalTerm="",observed={},recentClosed=[],connectionPick=null,logFollow=null;
function ownerFile(name,body){
 if(!match(name,/^[a-zA-Z0-9._-]{1,60}$/)||!length(body)||length(body)>1024*1024)return false;
 if(mode=="test")return true;
 let path=tmp+"owner-document";
 let answer;
 try{
  write(path,body);
  answer=cmd("curl -s --proto '=https' --connect-timeout 5 --max-time 25 --config "+transport+"curl-sendDocument"+
   " --form 'chat_id="+owner+"' --form 'document=@"+path+";filename="+name+"'");
 }catch(e){answer=null;}
 fs.unlink(path);
 return !!answer?.ok;
}
function currentConnections(){
 let answer=cmd("forkop clash_api GET /connections");
 return answer?.status==200?parse(answer.body)?.connections:null;
}
let monitorIp=require("core.ip");
function monitorRoutes(){
 let c=uci.cursor(),names=[];
 c.foreach("forkop","section",v=>{
  if(v.enabled!="0")push(names,v.label||v[".name"]);
 });
 return sort(names,(a,b)=>length(b)-length(a));
}
function connectionRoute(v,names){
 let known=function(tag){
  if(tag=="direct-out")return tag;
  for(let name in names)if(tag==name||substr(tag,0,length(name)+1)==name+"/")return name;
  return null;
 };
 let tags=v.chains||[];
 for(let i=length(tags)-1;i>=0;i--){
  let name=known(tags[i]);
  if(name)return name;
 }
 let rule=match(v.rule||"",/=>[[:space:]]*route\(([^)]+)\)/);
 let tag=rule?replace(trim(rule[1]),/^['"]|['"]$/g,""):"";
 return known(tag)||(tag&&!match(tag,/[[:cntrl:]]/)&&length(tag)<140?tag:"@unknown");
}
function connectionSource(m){
 let address=lc(trim(m.sourceIP||""));
 if(!monitorIp.valid_ip(address))return "@unknown";
 if(substr(address,0,4)=="127."||address=="::1"||substr(address,0,11)=="::ffff:127.")return "@system";
 return address;
}
function monitorDeviceNames(){
 let names={};
 for(let line in split(fs.readfile("/tmp/dhcp.leases")||"","\n")){
  let parts=split(trim(line),/[[:space:]]+/),ip=parts[2],name=parts[3];
  if(ip&&name&&name!="*"&&monitorIp.valid_ip(ip)&&!match(name,/[[:cntrl:]]/))names[lc(ip)]=label(name,32);
 }
 return names;
}
function sourceLabel(key,names){
 if(key=="@system")return "Система роутера";
 if(!key||key=="@unknown")return "Не определено";
 return names[key]?names[key]+" · "+key:key;
}
function routeLabel(key){
 return key=="direct-out"?"Напрямую":!key||key=="@unknown"?"Не определён":label(key,55);
}
function monitorCriteria(){return {term:monitorTerm,source:monitorSource,route:monitorRoute};}
function monitorHasFilter(f){return !!(f.term||f.source||f.route);}
function matchingConnections(list,f,names){
 let term=lc(f.term||"");
 return filter(list,v=>(!f.source||(v.source||"@unknown")==f.source)&&
  (!f.route||(v.route||"@unknown")==f.route)&&(!term||
  index(lc((v.address||"")+" "+(v.chain||"")+" "+sourceLabel(v.source,names)+" "+routeLabel(v.route)),term)>=0));
}
function connectionStarted(s){
 let m=match(s||"",/^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?Z$/);
 if(!m)return 0;
 return timegm({year:int(m[1]),mon:int(m[2]),mday:int(m[3]),hour:int(m[4]),min:int(m[5]),sec:int(m[6])});
}
function connectionDescription(v,names){
 let m=v.metadata||{},address=m.host||m.destinationIP||"—";
 if(!match(address,/^[a-zA-Z0-9.:%_-]+$/))address="—";
 let chain=join(" → ",slice(v.chains||[],0,5));
 return {address,line:label(address,60)+" · "+(m.network||"—")+" · ↑ "+dashSize(v.upload)+" ↓ "+dashSize(v.download),
  chain,source:connectionSource(m),route:connectionRoute(v,names),upload:v.upload,download:v.download,
  startedAt:match(v.start||"",/^[0-9]{4}-[0-9]{2}-[0-9]{2}T/)?v.start:"",
  opened:connectionStarted(v.start),port:match(""+(m.destinationPort||""),/^[0-9]{1,5}$/)?m.destinationPort:null};
}
let monitorSortLabels={time:"Время",download:"Скачано",upload:"Отправлено"};
function sortMonitorConnections(list,closed){
 let key=monitorSort.key;
 return sort(list,(a,b)=>{
  let x=key=="time"?(closed?(a.closed||0):(a.startedAt||"")):(a[key]||0);
  let y=key=="time"?(closed?(b.closed||0):(b.startedAt||"")):(b[key]||0);
  return x==y?0:(x<y?-1:1)*(monitorSort.descending?-1:1);
 });
}
function observeConnections(all){
 if(!all)return;
 let now={},t=time(),changed=false,names=monitorRoutes();
 for(let v in all){
  if(v.id){
   let d=connectionDescription(v,names);
   now[v.id]={id:v.id,...d};
  }
 }
 for(let id,prev in observed)if(!now[id]){
  unshift(recentClosed,{...prev,closed:t});
  changed=true;
 }
 let kept=slice(filter(recentClosed,item=>item.closed>=t-86400),0,300);
 if(length(kept)!=length(recentClosed))changed=true;
 recentClosed=kept;
 if(changed&&mode=="run")write(historyFile,sprintf("%J",recentClosed));
 observed=now;
 historyNext=t+12;
}
function connectionPanel(input,closed,note){
 let all=currentConnections();
 observeConnections(all);
 let rows=[],lines=closed?[]:[traffic()],view=closed?"closed":"connections",f=monitorCriteria(),names=monitorDeviceNames();
 if(note)unshift(lines,note);
 if(!all)push(lines,"Ядро не вернуло активные соединения.");
 if(closed)push(lines,"До 300 закрытых соединений за сутки. Короткие соединения между опросами могут не попасть в историю.");
 let list=closed?recentClosed:all?values(observed):[];
 let found=sortMonitorConnections(matchingConnections(list,f,names),closed);
 if(f.source)push(lines,"Устройство · "+sourceLabel(f.source,names));
 if(f.route)push(lines,"Маршрут · "+routeLabel(f.route));
 let offset=int(input||0);
 if(offset<0||offset>=length(found))offset=0;
 let following=!!(mid&&monitorFollow&&monitorFollow.mid==mid);
 if(following){monitorFollow.closed=closed;monitorFollow.offset=offset;}
 push(lines,(closed?"Недавно закрытые":"Активные")+": "+length(found)+" из "+length(list)+(monitorTerm?" · поиск: "+monitorTerm:""));
 let page=slice(found,offset,offset+7);
 connectionPick={seq:""+seq,until:time()+180,closed,ids:map(page,v=>v.id),page,criteria:f};
 for(let i=0;i<length(page);i++){
  let v=page[i];
  push(lines,v.line+"\n"+sourceLabel(v.source,names)+" · "+routeLabel(v.route)+(closed?" · "+dashAge(time()-v.closed)+" назад":""));
  push(rows,[button("Подробнее · "+label(v.address,35),"connshow:"+seq+":"+i)]);
 }
 let nav=[];
 if(offset>0)push(nav,button("‹ Назад",view+":"+(offset-7)));
 if(offset+7<length(found))push(nav,button("Далее ›",view+":"+(offset+7)));
 if(length(nav))push(rows,nav);
 push(rows,[button("Активные","connections:0"),button("Закрытые","closed:0")],
  [button("Устройство","connfacet:s:"+(closed?"c":"a")+":0"),button("Маршрут","connfacet:r:"+(closed?"c":"a")+":0")],
  [button("Поиск","connsearch:"+(closed?"c":"a")),button("Сбросить фильтры","connreset:"+(closed?"c":"a"))],
  map(keys(monitorSortLabels),key=>button(monitorSortLabels[key]+(key==monitorSort.key?(monitorSort.descending?" ↓":" ↑"):""),"connsort:"+key+":"+(closed?"c":"a"))),
  [button(following?"Остановить автообновление":"Автообновление","connfollow:"+view+":"+offset)],
  [button("Обновить",view+":"+offset)]);
 if(!closed&&length(found)&&monitorHasFilter(f))push(rows,[button("Закрыть совпавшие · "+length(found),"connmatching:"+seq,"danger")]);
 if(!closed&&length(list)&&!monitorHasFilter(f))push(rows,[button("Закрыть все соединения","conncloseall","danger")]);
 if(!closed&&closeJob)push(rows,[button("Ход закрытия","connjob")]);
 push(rows,...originalUrlRows,back());
 return card("Мониторинг",join("\n",lines),rows);
}
function refreshMonitor(){
 let follow=monitorFollow;
 if(!follow)return;
 let now=time();
 if(now<follow.next)return;
 let previousMid=mid,previousSeq=seq;
 mid=follow.mid;
 backgroundEdit=true;
 if(now>=follow.until)monitorFollow=null;
 try{
  // Each displayed snapshot has its own button references.
  seq="m"+now;
  let sent=connectionPanel(follow.offset,follow.closed);
  if(monitorFollow && !sent?.ok && index(sent?.description||"","message is not modified")<0)monitorFollow=null;
 }catch(e){monitorFollow=null;}
 seq=previousSeq;
 backgroundEdit=false;
 mid=previousMid;
 if(monitorFollow)monitorFollow.next=now+20;
}
function connectionDetail(id,indexText){
 let pick=connectionPick,i=int(indexText);
 if(pick?.seq!=id||time()>pick.until||!pick.page[i])return connectionPanel(0,false);
 let item=pick.page[i],rows=[];
 if(!pick.closed)push(rows,[button("Закрыть соединение","connclose:"+id+":"+i)]);
 push(rows,[button("‹ Соединения",pick.closed?"closed:0":"connections:0")]);
 let elapsed=item.opened?dashAge(max(0,(item.closed||time())-item.opened)):"нет данных";
 return card("Соединение",item.line+"\nПорт назначения · "+(item.port||"—")+"\nДлительность · "+elapsed+
  "\nУстройство · "+sourceLabel(item.source,monitorDeviceNames())+
  "\nМаршрут · "+routeLabel(item.route)+(item.chain?"\nЦепочка · "+label(item.chain,120):""),rows);
}
let diagnosticMask=require("diagnostics.mask");
function maskJournalLine(line){
 let clean=diagnosticMask.text(line||"",[],[]);
 clean=replace(clean,/\b[A-Za-z0-9._~+\/=-]{34,}\b/g,"[значение скрыто]");
 return replace(clean,/(authorization|password|passwd|token|secret|private_key|uuid)[[:space:]]*[:=][[:space:]]*[^[:space:],;]+/ig,"$1=[скрыто]");
}
function nativeLogLines(){
 let stream=fs.popen("forkop check_logs 2>/dev/null","r");
 if(!stream)return null;
 let raw=stream.read("all"),rc=stream.close();
 if(rc!=0)return null;
 return filter(split(raw||"","\n"),v=>length(v)>0);
}
function selectLogLines(lines,level,term){
 let query=lc(term||"");
 return filter(lines||[],line=>{
  let error=!!match(line,/\.(err|crit|alert|emerg)[[:space:]]|\b(ERROR|FATAL|PANIC)\b/i);
  let warning=!!match(line,/\.(warn|warning)[[:space:]]|\bWARN(ING)?\b/i);
  return (level=="error"?error:level=="warn"?warning&&!error:true)&&(!query||index(lc(line),query)>=0);
 });
}
function telegramTextParts(s,limit){
 let pages=[],start=0,units=0;
 for(let i=0;i<length(s);i++){
  let byte=ord(s,i);
  if((byte&192)==128)continue;
  let cost=byte>=240?2:1;
  if(units+cost>limit){push(pages,substr(s,start,i-start));start=i;units=0;}
  units+=cost;
 }
 if(length(s)>start)push(pages,substr(s,start));
 return pages;
}
function copyTextCard(title,note,body,rows){
 let single=telegramTextParts(body,256);
 if(length(single)==1)unshift(rows,[{text:"Копировать",copy_text:{text:single[0]}}]);
 return send("<b>"+esc(title)+"</b>\n\n"+esc(note)+(body?"\n\n<pre>"+esc(body)+"</pre>":""),rows,true);
}
let logCopySnapshot=null,opsJournal;
function copyJournal(level,ref,page){
 if(ref==null){
  let raw=nativeLogLines(),lines=selectLogLines(raw,level,journalTerm);
  if(!length(lines))return opsJournal(level,raw==null?"Журнал недоступен.":"Подходящих записей нет.");
  let text=join("\n",map(reverse(lines),maskJournalLine));
  logCopySnapshot={ref:""+seq,until:time()+180,level,pages:telegramTextParts(text,2800)};
 }
 let s=logCopySnapshot;
 if(!s||s.level!=level||(ref!=null&&s.ref!=ref)||time()>=s.until)
  return opsJournal(level,"Выборка устарела. Нажмите «Копировать выборку» ещё раз.");
 let i=min(max(0,int(page||0)),length(s.pages)-1),rows=[],nav=[];
 let prefix="logcopy:"+level+":"+s.ref+":";
 if(i>0)push(nav,button("‹ Назад",prefix+(i-1)));
 if(i+1<length(s.pages))push(nav,button("Далее ›",prefix+(i+1)));
 if(length(nav))push(rows,nav);
 push(rows,[button("Скачать эту выборку","logcopyfile:"+level+":"+s.ref),button("‹ Логи","journal:"+level)]);
 return copyTextCard("Выборка журнала",
  "Страница "+(i+1)+" / "+length(s.pages)+". Скопируйте текст из блока сообщения.",s.pages[i],rows);
}
function downloadLogSnapshot(level,ref){
 let s=logCopySnapshot;
 if(!s||s.level!=level||s.ref!=ref||time()>=s.until)return opsJournal(level,"Выборка устарела. Сформируйте её заново.");
 let text=join("",s.pages),parts=length(text)<=1024*1024?[text]:telegramTextParts(text,130000),sent=0;
 for(let i=0;i<length(parts);i++)
  if(ownerFile("forkop-selection-"+(i+1)+".txt",parts[i]))sent++;else break;
 return opsJournal(level,sent==length(parts)?"Выборка отправлена.":"Telegram принял файлов: "+sent+" из "+length(parts)+".");
}
opsJournal=function(level,note,page){
 let names={all:"Все",warn:"Предупреждения",error:"Ошибки"};
 if(!names[level])level="all";
 let following=logFollow?.mid==mid&&logFollow?.level==level&&time()<logFollow.until;
 let raw=nativeLogLines(),found=reverse(selectLogLines(raw,level,journalTerm)),pages=max(1,int((length(found)+4)/5));
 let p=min(max(0,int(page||0)),pages-1),lines=[];
 if(note)push(lines,note,"");
 if(journalTerm)push(lines,"Поиск · "+journalTerm);
 push(lines,raw==null?"Журнал недоступен.":"Записей · "+length(found)+" из "+length(raw)+" · страница "+(p+1)+" / "+pages);
 if(length(found))
  push(lines,"",join("\n\n",map(slice(found,p*5,p*5+5),v=>label(maskJournalLine(v),420))));
 let rows=[],nav=[];
 if(p>0)push(nav,button("‹ Новее","journal:"+level+":"+(p-1)));
 if(p+1<pages)push(nav,button("Старее ›","journal:"+level+":"+(p+1)));
 if(length(nav))push(rows,nav);
 push(rows,[button("Все","journal:all"),button("Предупреждения","journal:warn"),button("Ошибки","journal:error")],
  [button("Поиск","logsearch:"+level),button("Сбросить поиск","logreset:"+level)],
  [button("Копировать выборку","logcopy:"+level),button("Скачать выборку","logexport:"+level)],
  [button("Скачать оригинал","lograw")],
  [button("Обновить","journal:"+level),button(following?"Остановить автообновление":"Автообновление","log"+(following?"stop":"follow")+":"+level)],
  ...originalUrlRows,back());
 return card("Логи · "+names[level],join("\n",lines),rows);
};
function sendLogFile(level,rawMode){
 let all=nativeLogLines();
 if(all==null)return opsJournal(level,"Журнал недоступен.");
 let selected=rawMode?all:selectLogLines(all,level,journalTerm);
 if(!length(selected))return opsJournal(level,"Подходящих записей нет.");
 let chunks=[],buffer="";
 for(let line in selected){
  let next=(rawMode?line:maskJournalLine(line))+"\n";
  if(length(buffer)+length(next)>230000&&length(buffer)){push(chunks,buffer);buffer="";}
  buffer+=next;
 }
 if(length(buffer))push(chunks,buffer);
 let sent=0;
 for(let i=0;i<length(chunks);i++){
  let name=(rawMode?"forkop-log-original":"forkop-log-filtered")+(length(chunks)>1?"-"+(i+1):"")+".txt";
  if(ownerFile(name,chunks[i]))sent++;else break;
 }
 return opsJournal(level,sent==length(chunks)?"Журнал отправлен.":"Telegram принял файлов: "+sent+" из "+length(chunks)+".");
}
function updateLogFollow(){
 if(!logFollow||time()<logFollow.next)return;
 let current=logFollow,previous=mid;
 mid=current.mid;
 backgroundEdit=true;
 try{
  if(time()>=current.until){logFollow=null;opsJournal(current.level,"Автообновление завершено.");}
  else {current.next=time()+5;opsJournal(current.level);}
 }catch(e){logFollow=null;}
 backgroundEdit=false;mid=previous;
}
let nativeInstaller=require("service.installer"),componentFollow=null;
function installerStatus(){
 let size=fs.stat(nativeInstaller.paths.output)?.size||0;
 return nativeInstaller.status(size);
}
function sameInstaller(job,id){
 return !!(id&&match(id,/^[0-9]+-[0-9]+$/)&&job?.id==id);
}
function installerRpc(method,id,data){
 let bus=require("ubus").connect(),result=null;
 if(!bus)return null;
 try{result=bus.call(nativeInstaller.OBJECT_NAME,method,data==null?{id}:{id,data});}catch(e){}
 bus.disconnect();
 return result;
}
function componentJobCard(note){
 let job=installerStatus();
 let lines=["Состояние: "+(job?.running?"выполняется":job?.id?"завершено":"операций нет")];
 if(note)unshift(lines,note,"");
 if(job?.action)push(lines,"Операция: "+job.action);
 if(job?.variant)push(lines,"Вариант: "+job.variant);
 if(job?.running&&job.started_at)push(lines,"Прошло: "+dashAge(max(0,time()-job.started_at)));
 if(job?.running&&job.stop_requested)push(lines,"Остановка запрошена.");
 if(job?.interrupted)push(lines,"Операция прервана.");
 if(job?.exit!=null)push(lines,"Код завершения: "+job.exit);
 if(job?.changed!=null)push(lines,"Компоненты изменены: "+(job.changed?"да":"нет"));
 let rows=[[button("Обновить ход операции","componentjob"),button("Скачать журнал","componentlog")]];
 if(job?.id)push(rows,[button("Вывод установщика","compout:"+job.id)]);
 if(job?.running&&!job.stop_requested)push(rows,[button("Остановить установщик","compstop:"+job.id,"danger")]);
 push(rows,[button("‹ Компоненты","components")],back());
 return card("Установщик Forkop",join("\n",lines),rows);
}
function installerPlainText(text){
 let output=replace(text||"",/\x1b\][^\x07\n]*(\x07|\x1b\\)/g,"");
 output=replace(output,/\x1b\[[0-?]*[ -\/]*[@-~]/g,"");
 output=replace(replace(output,/\r\n/g,"\n"),/\r/g,"\n");
 return join("\n",map(split(output,"\n"),line=>maskJournalLine(replace(line,/[[:cntrl:]]/g,""))));
}
function componentOutput(id,page,note){
 let job=installerStatus();
 if(!sameInstaller(job,id))return componentJobCard("Откройте вывод текущей операции.");
 let file=fs.open(nativeInstaller.paths.output,"r"),raw=file?.read(nativeInstaller.OUTPUT_LIMIT)||"";
 file?.close();
 if(!sameInstaller(installerStatus(),id))return componentJobCard("Операция сменилась. Откройте текущий вывод.");
 let text=installerPlainText(substr(raw,0,nativeInstaller.whole_characters(raw))),pages=telegramTextParts(text,2800),
  i=page==null?max(0,length(pages)-1):min(max(0,int(page)),max(0,length(pages)-1));
 let prefix="compout:"+id+":",nav=[],rows=[];
 if(i>0)push(nav,button("‹ Раньше",prefix+(i-1)));
 if(i+1<length(pages))push(nav,button("Позже ›",prefix+(i+1)));
 if(length(nav))push(rows,nav);
 push(rows,[button("К последним строкам","compout:"+id)]);
 if(job.running){
  let following=!!(mid&&componentFollow?.mid==mid);
  push(rows,[button(following?"Остановить просмотр":"Следить за выводом","compfollow:"+id)]);
  if(!job.stop_requested){
   if(job.interactive)push(rows,[button("Да · y","compinput:"+id+":yes"),button("Нет · n","compinput:"+id+":no"),button("Enter","compinput:"+id+":enter")],
    [button("Ввести ответ","comptext:"+id),button("Tab","compinput:"+id+":tab"),button("Backspace","compinput:"+id+":erase")]);
   push(rows,[button("Остановить установщик","compstop:"+id,"danger")]);
  }
 }
 push(rows,[button("‹ Ход операции","componentjob"),button("Скачать журнал","componentlog")],back());
 let status=job.running?(job.stop_requested?"Остановка запрошена.":"Операция выполняется."):"Операция завершена.";
 return copyTextCard("Вывод установщика",join("\n",filter([note,status,
  length(pages)?"Страница "+(i+1)+" / "+length(pages):"Вывод пока пуст."],x=>!!x)),pages[i]||"",rows);
}
function updateComponentFollow(){
 let follow=componentFollow,now=time();
 if(!follow||now<follow.next)return;
 let oldMid=mid;
 mid=follow.mid;backgroundEdit=true;
 try{
  let job=installerStatus();
  if(now>=follow.until||!sameInstaller(job,follow.id)||!job?.running)componentFollow=null;
  let sent=componentOutput(follow.id,null,now>=follow.until?"Автообновление завершено.":null);
  if(!sent?.ok&&index(sent?.description||"","message is not modified")<0)componentFollow=null;
 }catch(e){componentFollow=null;}
 backgroundEdit=false;mid=oldMid;
 if(componentFollow)componentFollow.next=now+12;
}
function componentRemoveCard(){
 return card("Удаление Forkop","Штатный установщик удалит Forkop и его ядро. VPN остановится, а управление Forkop из этого чата может стать недоступно. Выберите, что сделать с конфигурацией.",[
  [button("Удалить, сохранив настройки","componentremove:keep","danger")],
  [button("Удалить вместе с настройками","componentremove:purge","danger")],
  [button("Отмена","components")],back()]);
}
function askInstallerAction(action,note){
 if(!mid)return componentJobCard("Откройте действие из меню «Компоненты».");
 let result=ask(action,note);
 if(result?.ok)pending.message=result.result?.message_id||mid;
 else pending=null;
 return result;
}
function componentAction(op,id,arg){
 let input={yes:"y\n",no:"n\n",enter:"\n",tab:"\t",erase:chr(127)};
 if(op=="componentremove"){
  if(id==null)return componentRemoveCard();
  if(index(["keep","purge"],id)<0)return componentRemoveCard();
  if(installerStatus()?.running)return componentJobCard("Сначала завершите текущую операцию установщика.");
  return askInstallerAction({supportAction:"installerRemove",purge:id=="purge"},
   id=="purge"?"Удалить Forkop и ядро вместе с конфигурацией? VPN и управление Forkop из бота могут отключиться.":
    "Удалить Forkop и ядро, сохранив конфигурацию? VPN и управление Forkop из бота могут отключиться.");
 }
 if(op=="compout")return componentOutput(id,arg);
 let job=installerStatus();
 if(!sameInstaller(job,id)||!job?.running)return componentJobCard("Эта операция установщика уже завершилась или сменилась.");
 if(op=="compfollow"){
  if(!mid)return componentOutput(id);
  componentFollow=componentFollow?.mid==mid?null:{id,mid,next:time()+12,until:time()+300};
  let result=componentOutput(id);
  if(componentFollow&&result?.result?.message_id)componentFollow.mid=result.result.message_id;
  if(!result?.ok&&index(result?.description||"","message is not modified")<0)componentFollow=null;
  return result;
 }
 if(op=="compstop"&&!job.stop_requested)return askInstallerAction({supportAction:"installerStop",id},
  "Запросить остановку текущей операции установщика Forkop? Штатный установщик обработает запрос на ближайшем допустимом этапе.");
 if(op=="comptext"&&job.interactive&&!job.stop_requested){
  editing={installerInput:id,until:time()+90};
  return card("Ответ установщику","Пришлите один ответ на текущий вопрос установщика. Бот передаст его с Enter.",[[button("Отмена","compout:"+id)]]);
 }
 if(op=="compinput"&&job.interactive&&!job.stop_requested&&input[arg]){
  let result=mode=="run"?installerRpc("input",id,input[arg]):null;
  return componentOutput(id,null,result?.accepted?"Ответ передан установщику.":"Установщик не подтвердил приём ответа.");
 }
 return componentOutput(id);
}
function submitInstallerText(id,value){
 let job=installerStatus();
 if(!sameInstaller(job,id)||!job?.running||!job.interactive||job.stop_requested)
  return componentJobCard("Операция завершилась, сменилась или перестала принимать ввод.");
 if(!length(trim(value))||length(value)>900||match(value,/[[:cntrl:]]/))
  return componentOutput(id,null,"Нужна одна строка до 900 байт.");
 let result=mode=="run"?installerRpc("input",id,value+"\n"):null;
 return componentOutput(id,null,result?.accepted?"Ответ передан установщику.":"Установщик не подтвердил приём ответа.");
}
let diagnosticsSnapshot=null;
function diagnosticCapture(){
 let service=cmd("forkop check_service"),p=service?.running?proxies():null;
 let routes=map(dashboardSections(),v=>{
  let name=v.label||v[".name"],entry=p?.[name],selected=entry?.now,nested=p?.[selected]?.now;
  return {name,selected,nested,tag:selected||name,
   result:!service?.running?"Forkop остановлен":!p?"Clash API недоступен":!entry?"Секция отсутствует в ядре":null};
 });
 return {at:time(),system:cmd("forkop get_system_info"),service,
  dns:cmd("forkop check_dns"),traffic:cmd("forkop check_traffic"),servers:cmd("forkop check_servers"),routes};
}
applyRouteReport=function(sections,runtime){
 if(!length(sections))return "";
 let results=[];
 for(let v in sections){
  let name=v.label||v[".name"],entry=runtime?.[name];
  let delay=entry?latency(entry.now||name,1200):0;
  push(results,label(name,48)+" · "+(!entry?"нет в ядре":delay?delay+" мс":"проба не ответила"));
 }
 return "\n\nПроверка каждой секции\n"+join("\n",results);
};
function routeDiagnosticLine(r){
 let nodeText=r.selected?"\n"+routeCaption(r,100):"";
 return label(r.name,50)+nodeText+"\n"+(r.result||"Проверка не запускалась");
}
function checkRoutePage(d,page,recheck){
 let rows=[],nav=[],size=4,count=length(d.routes),indexPage=min(max(0,int(page||0)),max(0,int((count-1)/size)));
 let batch=slice(d.routes,indexPage*size,indexPage*size+size);
 for(let r in batch){
  if(!r.result||(recheck&&r.checked)){
   let response=null;
   try{response=clash.request("GET","/proxies/"+encode(r.tag)+"/delay"+latencyQuery(1500),"");}catch(e){}
   let delay=parse(response?.body||"")?.delay;
   r.result=response?.status==200&&delay>0?delay+" мс":response?.status==504?"Узел не ответил вовремя":
    response?.status==404?"Узел отсутствует в ядре":response?.status==503?"Проверка узла завершилась ошибкой":"Clash API не вернул результат";
   r.checked=true;
  }
 }
 if(indexPage>0)push(nav,button("‹ Назад","diagroute:"+(indexPage-1)));
 if((indexPage+1)*size<count)push(nav,button("Далее ›","diagroute:"+(indexPage+1)));
 if(length(nav))push(rows,nav);
 if(count)push(rows,[button("Проверить страницу снова","diagroute:"+indexPage+":retry")]);
 push(rows,[button("‹ Сводка","diagdetail:summary")],[button("Запустить новую диагностику","diagnostics")]);
 return card("Диагностика · Секции",join("\n\n",map(batch,routeDiagnosticLine))||"Нет включённых секций Connection.",rows);
}
let diagnosticSections={service:"Служба",dns:"DNS",traffic:"Трафик",routes:"Секции",servers:"VPN-серверы"};
function detailText(d,key){
 if(!d)return "Запустите проверку.";
 let a=d[key],rows=[];
 if(key=="routes"){
  return join("\n\n",map(a||[],routeDiagnosticLine))||"Нет включённых секций Connection.";
 }
 if(!a)return "Проверка недоступна.";
 if(key=="service"){
  push(rows,"Устройство · "+(d.system?.device_model||"—"),"OpenWrt · "+(d.system?.openwrt_version||"—"),
   "Служба · "+(a.running?"работает":"остановлена")+(a.running?" · "+dashAge(a.uptime):""),
   "Ядро · "+(a.core?.version||"не установлено")+(a.core?.variant?" · "+a.core.variant:""),
   "Память · "+dashSize((a.memory?.available_kb||0)*1024)+" свободно из "+dashSize((a.memory?.total_kb||0)*1024));
  if(a.core?.outdated)push(rows,"Требуется ядро "+(a.core.required||"новее установленного")+".");
  if(a.last_error)push(rows,"Последняя ошибка · "+label(maskJournalLine(a.last_error),240));
  let conflicts=a.conflicts||[];
  push(rows,"Конфликты · "+length(conflicts),"Другие процессы sing-box · "+length(a.foreign_sing_box||[]));
  for(let v in slice(conflicts,0,8)){
   let name=type(v)=="object"?(v.name||v.table||v.chain||v.kind||"перехватчик трафика"):v;
   push(rows,"• "+label(maskJournalLine(""+name),95));
  }
 }else if(key=="dns"){
  for(let pair in [["main","Основной DNS"],["bootstrap","Bootstrap DNS"],["local","Локальный DNS"]]){
   let v=a[pair[0]];
   push(rows,pair[1]+" · "+(!v?"не используется":v.answered?"ответил":"нет ответа")+
    (v?.answered&&v.ms>=0?" · "+v.ms+" мс":"")+(v?.status?" · "+v.status:""));
   let servers=type(v?.servers)=="array"?join(", ",v.servers):v?.servers;
   if(servers)push(rows,label(maskJournalLine(servers),160));
  }
 }else if(key=="traffic"){
  let r=a.router,e=a.exit;
  push(rows,"Трафик роутера · "+(r?.excluded?"исключён из правил":r?.answered?"проверка ответила":"нет ответа"),
   "DNS через Forkop · "+(r?.dns_fakeip?"да":"не подтверждён"),
   "FakeIP · "+(r?.fakeip?"да":"не подтверждён"),
   "Выход через секцию · "+(e?.answered?"доступен":"не подтверждён"));
  if(e?.section)push(rows,"Проверенная секция · "+label(e.section,65));
 }else if(key=="servers"){
  push(rows,a.behind_cgnat?"WAN за CGNAT. Входящие подключения через интернет ограничены.":"CGNAT по результату проверки не обнаружен.");
  let servers=a.items||[];
  push(rows,"Включённых серверов · "+length(servers));
  for(let v in slice(servers,0,14)){
   push(rows,"\n"+label(v.label||"Сервер",45)+" · "+(v.protocol||"—"));
   if(v.protocol=="tailscale"){
    push(rows,v.connected?"Tailscale подключён":"Tailscale · "+(v.state||"вне сети"));
    if(v.key_expired)push(rows,"Срок ключа истёк.");
    if(v.exit_node_pending||v.pending_routes)push(rows,"Требуется одобрение маршрутов или выходного узла.");
   }else{
    push(rows,(v.transports||"—")+" · порт "+(v.port||"—")+" · "+(v.listening?"прослушивается":"ответ не обнаружен"));
    if(!v.runtime)push(rows,"Сервер отсутствует в конфигурации работающего ядра.");
    if(v.owners)push(rows,"Порт занят · "+label(maskJournalLine(v.owners),90));
    if(v.exposed)push(rows,"Межсетевой экран · "+(v.firewall_open?"открыт":"закрыт"));
    if(v.public_host)push(rows,"Публичное имя · "+(v.resolved?"разрешается":"не разрешается")+(v.resolved&&!v.matches_wan?" · отличается от WAN":""));
   }
  }
  if(length(servers)>14)push(rows,"Ещё серверов · "+(length(servers)-14));
 }
 return join("\n",rows);
}
function detailedDiagnostics(key,refresh){
 if(refresh||!diagnosticsSnapshot||time()-diagnosticsSnapshot.at>180)diagnosticsSnapshot=diagnosticCapture();
 let d=diagnosticsSnapshot,rows=[];
 if(key=="routes")return checkRoutePage(d,0,false);
 if(diagnosticSections[key]){
  push(rows,[button("‹ Сводка","diagdetail:summary")],[button("Запустить проверку","diagnostics")]);
  return card("Диагностика · "+diagnosticSections[key],detailText(d,key),rows);
 }
 push(rows,[button("Служба","diagdetail:service"),button("DNS","diagdetail:dns")],
  [button("Трафик","diagdetail:traffic"),button("Секции","diagdetail:routes")],
  [button("VPN-серверы","diagdetail:servers")],
  [button("Проверить снова","diagnostics"),button("Скачать отчёт","diagfile")],
  [button("‹ Статус","status")],back());
 let text="Forkop · "+(d.service?.running?"работает":d.service?"остановлен":"нет ответа")+
  "\nОсновной DNS · "+(d.dns?.main?.answered?"ответил":"нет ответа")+
  "\nВключённых секций Connection · "+length(d.routes||[])+"\nВключённых VPN-серверов · "+length(d.servers?.items||[]);
 return card("Диагностика",text,rows);
}
function sendDiagnosticReport(){
 if(!diagnosticsSnapshot||time()-diagnosticsSnapshot.at>180)diagnosticsSnapshot=diagnosticCapture();
 let report=cmd("forkop report masked");
 if(report){
  let checks=[];
  for(let key,title in diagnosticSections)push(checks,title+"\n"+detailText(diagnosticsSnapshot,key));
  report.checks=join("\n\n",checks);
 }
 return card("Диагностика",report&&ownerFile("forkop-report.json",sprintf("%.2J",report))?"Диагностический отчёт с маскированными данными отправлен.":"Не удалось сформировать или отправить отчёт.",[[button("‹ Диагностика","diagdetail:summary")],back()]);
}
function connectionFacet(kind,closed,offset){
 if(index(["s","r"],kind)<0)return connectionPanel(0,closed);
 let all=currentConnections();observeConnections(all);
 if(!closed&&!all)return connectionPanel(0,false,"Не удалось получить устройства и маршруты.");
 let valuesFound={},names=monitorDeviceNames(),labelFor=k=>kind=="s"?sourceLabel(k,names):routeLabel(k);
 let criteria=monitorCriteria();
 // The other facet and search stay in effect when opening the choices.
 if(kind=="s")criteria.source="";else criteria.route="";
 for(let v in matchingConnections(closed?recentClosed:values(observed),criteria,names)){
  let key=(kind=="s"?v.source:v.route)||"@unknown";
  valuesFound[key]=(valuesFound[key]||0)+1;
 }
 let list=sort(keys(valuesFound),(a,b)=>{let x=lc(labelFor(a)),y=lc(labelFor(b));return x<y?-1:x>y?1:0;});
 let page=int(offset||0);
 if(page<0||page>=length(list))page=0;
 let members=slice(list,page,page+8),suffix=closed?"c":"a",action="connfacet:"+kind+":"+suffix+":";
 let selected=kind=="s"?monitorSource:monitorRoute;
 monitorFacet={seq:""+seq,until:time()+180,kind,closed,members};
 let rows=[[button(!selected?"✓ Все":"Все","connfacpick:"+seq+":all")]];
 for(let i=0;i<length(members);i++){
  let key=members[i];
  push(rows,[button((selected==key?"✓ ":"")+label(labelFor(key),52)+" · "+valuesFound[key],"connfacpick:"+seq+":"+i)]);
 }
 let nav=[];
 if(page>0)push(nav,button("‹ Назад",action+(page-8)));
 if(page+8<length(list))push(nav,button("Далее ›",action+(page+8)));
 if(length(nav))push(rows,nav);
 push(rows,[button("‹ Соединения",closed?"closed:0":"connections:0")],back());
 return card(kind=="s"?"Устройства":"Маршруты",selected?"Сейчас · "+labelFor(selected):"Выберите значение.",rows);
}
function connectFilterPick(token,indexText){
 let m=monitorFacet;
 if(!m||m.seq!=token||time()>m.until||
    (indexText!="all"&&(!match(indexText||"",/^[0-7]$/)||!m.members[int(indexText)])))
  return connectionPanel(0,m?.closed||false,"Список фильтров устарел.");
 let value=indexText=="all"?"":m.members[int(indexText)];
 if(m.kind=="s")monitorSource=value;else monitorRoute=value;
 return connectionPanel(0,m.closed);
}
function currentMatches(all,criteria){
 let names=monitorRoutes(),devices=monitorDeviceNames(),list=[];
 for(let v in all||[]){
  if(!match(v.id||"",/^[a-fA-F0-9-]{16,50}$/))continue;
  push(list,{id:v.id,...connectionDescription(v,names)});
 }
 return matchingConnections(list,criteria,devices);
}
function confirmedCloseIds(all,criteria,ids){
 let began={};
 for(let id in ids)began[id]=true;
 return map(filter(currentMatches(all,criteria),v=>began[v.id]),v=>v.id);
}
function askCloseMatching(token){
 let p=connectionPick;
 if(!mid||p?.seq!=token||p.closed||time()>p.until||!monitorHasFilter(p.criteria))return connectionPanel(0,false,"Обновите список перед закрытием.");
 let all=currentConnections();
 if(!all)return connectionPanel(0,false,"Ядро не вернуло активные соединения.");
 let ids=map(currentMatches(all,p.criteria),v=>v.id);
 if(!length(ids))return connectionPanel(0,false,"Совпавших активных соединений уже нет.");
 let f=p.criteria,names=monitorDeviceNames(),notes=["Закрыть совпавшие соединения — "+length(ids)+"?"];
 if(f.source)push(notes,"Устройство · "+sourceLabel(f.source,names));
 if(f.route)push(notes,"Маршрут · "+routeLabel(f.route));
 if(f.term)push(notes,"Поиск · "+f.term);
 push(notes,"В запрос войдут соединения из этой выборки, которые ещё активны к моменту подтверждения.");
 let result=ask({supportAction:"disconnectMatching",criteria:f,ids},join("\n",notes));
 if(result?.ok)pending.message=result.result?.message_id||mid;else pending=null;
 return result;
}
function closeJobPanel(){
 let job=closeJob;
 if(!job)return connectionPanel(0,false,"Закрытие соединений ещё не запускалось.");
 let progress=job.index<length(job.ids);
 let text=(progress?"Выполняется":"Готово")+"\nПроверено · "+job.index+" / "+length(job.ids)+
  "\nЗакрыто · "+job.ok+"\nУже завершились · "+job.gone+"\nОшибок · "+job.failed;
 return card("Закрытие совпавших",text,[
  ...(progress?[[button("Обновить прогресс","connjob")]]:[]),[button("‹ Активные соединения","connections:0")],back()]);
}
function startCloseMatching(a){
 if(closeJob&&closeJob.index<length(closeJob.ids))return closeJobPanel();
 if(!monitorHasFilter(a.criteria))return connectionPanel(0,false,"Для выборочного закрытия выберите фильтр.");
 let all=currentConnections();
 if(!all)return connectionPanel(0,false,"Не удалось повторно получить список соединений.");
 let ids=confirmedCloseIds(all,a.criteria,a.ids);
 if(!length(ids))return connectionPanel(0,false,"Соединения из подтверждённой выборки уже завершились.");
 closeJob={ids,index:0,ok:0,gone:0,failed:0,mid};
 let response=closeJobPanel();
 if(response?.result?.message_id)closeJob.mid=response.result.message_id;
 if(!response?.ok)closeJob.mid=null;
 return response;
}
function advanceCloseJob(){
 let job=closeJob;
 if(!job||job.index>=length(job.ids))return;
 for(let i=0;i<3&&job.index<length(job.ids);i++){
  let id=job.ids[job.index++];
  try{
   let answer=clash.request("DELETE","/connections/"+id,"");
   if(answer?.status>=200&&answer?.status<300)job.ok++;
   else if(answer?.status==404)job.gone++;
   else job.failed++;
  }catch(e){job.failed++;}
 }
 if(job.mid&&(job.index>=length(job.ids)||job.index%9==0)){
  let old=mid;mid=job.mid;
  try{closeJobPanel();}catch(e){}
  mid=old;
 }
}
function monitorActions(action){
 let p=split(action,":");
 if(p[0]=="connsort"&&monitorSortLabels[p[1]]){
  monitorSort={key:p[1],descending:monitorSort.key!=p[1]||!monitorSort.descending};
  return connectionPanel(0,p[2]=="c");
 }
 if(p[0]=="connfollow"&&mid){
  let closed=p[1]=="closed",offset=int(p[2]||0),now=time();
  monitorFollow=monitorFollow?.mid==mid?null:{mid,closed,offset,next:now+20,until:now+300};
  let result=connectionPanel(offset,closed);
  if(monitorFollow&&result?.result?.message_id)monitorFollow.mid=result.result.message_id;
  if(!result?.ok&&index(result?.description||"","message is not modified")<0)monitorFollow=null;
  return result;
 }
 if(p[0]=="connfacet")return connectionFacet(p[1],p[2]=="c",p[3]);
 if(p[0]=="connfacpick")return connectFilterPick(p[1],p[2]);
 if(p[0]=="connmatching")return askCloseMatching(p[1]);
 if(p[0]=="connjob")return closeJobPanel();
 return connectionPanel(0,false);
}
function supportOperations(op,id,arg){
 if(op=="connections"||op=="monitor"||op=="closed")return connectionPanel(id,op=="closed");
 if(op=="connshow")return connectionDetail(id,arg);
 if(op=="connsearch"){
  editing={opsInput:"monitor",closed:id=="c",until:time()+180};
  return card("Поиск соединений","Введите часть адреса, имени устройства или маршрута.",[[button("Отмена",id=="c"?"closed:0":"connections:0")]]);
 }
 if(op=="connreset"){monitorTerm="";monitorSource="";monitorRoute="";return connectionPanel(0,id=="c");}
 if(op=="conncloseall"){
  if(monitorHasFilter(monitorCriteria()))return connectionPanel(0,false,"Включены фильтры. Доступно закрытие совпавших соединений.");
  return ask({supportAction:"disconnect",path:"/connections"},"Закрыть все активные соединения sing-box? Приложения смогут подключиться снова.");
 }
 if(op=="connclose"){
  let item=connectionPick?.seq==id&&!connectionPick.closed&&time()<connectionPick.until?connectionPick.page[int(arg)]:null;
  if(!item||!match(item.id,/^[a-fA-F0-9-]{16,50}$/))return connectionPanel(0,false);
  return ask({supportAction:"disconnect",path:"/connections/"+item.id},"Закрыть соединение с "+item.address+"?");
 }
 if(op=="journal"||op=="logs")return opsJournal(id,null,arg);
 if(op=="logsearch"){
  editing={opsInput:"logs",level:id,until:time()+180};
  return card("Поиск в журнале","Введите часть текста из отображаемого журнала.",[[button("Отмена","journal:"+id)]]);
 }
 if(op=="logreset"){journalTerm="";return opsJournal(id);}
 if(op=="logexport")return sendLogFile(id,false);
 if(op=="lograw")return ask({supportAction:"rawlog"},"Отправить оригинал журнала в этот личный чат? В нём могут быть адреса, ссылки и ключи.");
 if(op=="logfollow"&&mid){
  logFollow={mid,level:id,next:time()+5,until:time()+300};
  return opsJournal(id);
 }
 if(op=="logstop"){logFollow=null;return opsJournal(id);}
 if(op=="diagfile")return sendDiagnosticReport();
 if(op=="diagdetail")return detailedDiagnostics(id,false);
 if(op=="diagnostics")return detailedDiagnostics(null,true);
 if(op=="service"&&index(["start","stop","restart","reload","enable","disable"],id)>=0){
  let names={start:"Запустить Forkop",stop:"Остановить Forkop",restart:"Перезапустить Forkop",reload:"Перечитать текущую конфигурацию",enable:"Включить автозапуск",disable:"Выключить автозапуск"};
  return ask({supportAction:"service",command:id},names[id]+"?"+(index(["stop","restart","reload"],id)>=0?" VPN временно может отключиться.":""));
 }
 if(op=="componentjob")return componentJobCard();
 if(op=="componentlog"){
  let f=fs.popen("forkop installer_log 2>/dev/null | tail -120","r");
  let value=f?.read("all");f?.close();
  let sanitized=installerPlainText(replace(value||"",/https?:\/\/[^[:space:]<>"]+/g,"[адрес скрыт]"));
  return card("Журнал установщика",ownerFile("forkop-install.log",sanitized)?"Журнал отправлен.":"Журнал пока недоступен.",[[button("‹ Ход операции","componentjob")],back()]);
 }
 if(op=="componentvariants")return card("Вариант ядра","Выберите сборку sing-box. Перед запуском потребуется подтверждение.",[
  [button("Base","componentinstall:base"),button("Full","componentinstall:full"),button("Tiny","componentinstall:tiny")],[button("‹ Компоненты","components")]]);
 if(op=="componentinstall"&&index(["base","full","tiny","update"],id)>=0)
  return ask({supportAction:"installer",variant:id},(id=="update"?"Запустить штатное обновление Forkop?":"Установить вариант ядра "+id+"?")+" Во время операции VPN и бот могут быть временно недоступны.");
 return home();
}
function installerStartCommand(a){
 if(a.supportAction=="installerRemove")
  return "forkop installer_start uninstall '' "+(a.purge?"1":"0")+" ru";
 if(a.supportAction!="installer")return null;
 if(a.variant=="update")return "forkop installer_start update '' 0 ru";
 return index(["base","full","tiny"],a.variant)>=0?"forkop installer_start variant "+a.variant+" 0 ru":null;
}
function performSupport(a){
 if(mode!="run")return home();
 if(a.supportAction=="rawlog")return sendLogFile("all",true);
 if(a.supportAction=="disconnectMatching")return startCloseMatching(a);
 if(a.supportAction=="disconnect"&&match(a.path,/^\/connections(\/[a-fA-F0-9-]{16,50})?$/)){
  let r=clash.request("DELETE",a.path,"");
  return card("Мониторинг",r?.status>=200&&r?.status<300?"Запрос на закрытие выполнен.":"Ядро не подтвердило закрытие.",[[button("Обновить список","connections:0")],back()]);
 }
 if(a.supportAction=="service"&&index(["start","stop","restart","reload","enable","disable"],a.command)>=0){
  let rc=system("/etc/init.d/forkop "+a.command+" >/dev/null 2>&1");
  let state=cmd("forkop get_ui_state")?.service?.forkop;
  return card("Статус",(rc==0?"Команда выполнена.":"Команда завершилась ошибкой.")+"\n\n"+status()+
   "\nАвтозапуск: "+(state?.enabled?"включён":"выключен"),[[button("‹ Статус","status")],back()]);
 }
 if(a.supportAction=="installerStop"){
  let current=installerStatus();
  if(!sameInstaller(current,a.id)||!current.running||current.stop_requested)
   return componentJobCard("Эта операция уже завершается или сменилась.");
  let response=installerRpc("stop",a.id);
  return componentJobCard(response?.accepted?"Установщик принял запрос на остановку.":"Установщик не подтвердил остановку.");
 }
 let command=installerStartCommand(a);
 if(command){
  if(installerStatus()?.running)return componentJobCard("Установщик уже выполняет операцию.");
  let pendingDraft=fs.stat(draft)&&fs.readfile(draft)!=fs.readfile(live);
  if(pendingDraft||system("test -z \"$(uci changes forkop)\"")!=0)
   return card("Компоненты","Есть неприменённые настройки. Примените или сбросьте черновик перед запуском установщика.",[[button("Секции","sections"),button("Компоненты","components")],back()]);
  let job=cmd(command);
  return job?.success&&job?.started?componentJobCard("Установщик запущен."):
   componentJobCard(job?.success?"Установщик уже выполняет другую операцию.":"Штатный установщик не подтвердил запуск.");
 }
 return home();
}

let routeExtras={
 subscription_url:{
  subscription_update_interval:"Интервал обновления",include_regex:"Фильтр включения",exclude_regex:"Фильтр исключения",
  override_prefix:"Префикс имён",override_suffix:"Суффикс имён",header:"HTTP-заголовки",override_rename:"Правила переименования",override_patch:"JSON-параметры узлов"
 },
 section_interface:{
  display_name:"Имя интерфейса",domain_resolver_dns_server:"DNS-серверы интерфейса"
 }
};
function routeExtraCard(id,note){
 let c=cursor(),child=c.get_all("forkop",id),kind=child?.[".type"],f=routeExtras[kind];
 let v=child?.section?c.get_all("forkop",child.section):null;
 if(!f||v?.[".type"]!="section"||v.action!="connection")return sections();
 let rows=[],lines=[],local=kind=="subscription_url"&&substr(child.url||"",0,1)=="/";
 if(note)push(lines,note);
 if(local)push(lines,"Источник · локальный файл "+label(split(child.url,"/")[-1],45));
 for(let key,title in f){
  if(local&&index(["subscription_update_interval","header"],key)>=0)continue;
  let value=key=="override_patch"?(child[key]?"задано":"не задано"):key=="header"?"записей "+length(listOf(child[key])):label(join(", ",listOf(child[key]))||"—",60);
  push(lines,title+": "+value);
  push(rows,[button(title,"childfield:"+id+":"+key)]);
 }
 let toggles=kind=="subscription_url"?{subscription_update_enabled:"Автообновление",show_dashboard_metadata:"На дашборде",download_via_proxy_enabled:"Загружать через секцию"}:{domain_resolver_enabled:"DNS через интерфейс"};
 for(let key,title in toggles){
  if(local)continue;
  let defaultOn=index(["subscription_update_enabled","show_dashboard_metadata"],key)>=0;
  let on=(child[key]??(defaultOn?"1":"0"))=="1";
  push(rows,[button((on?"✓ ":"○ ")+title,"childtoggle:"+id+":"+key)]);
 }
 if(kind=="subscription_url"){
  push(rows,[button("Подключать узлы через секцию","cascade:"+id),button("Исключить протоколы","excludetypes:"+id)]);
  let alias={all:"Все узлы",include:"Включать по фильтру",exclude:"Исключать по фильтру"};
  for(let key,title in alias)push(rows,[button(((child.server_filter_mode||"all")==key?"✓ ":"")+title,"childmode:"+id+":"+key)]);
 }
 if(kind=="subscription_url"&&!local&&child.download_via_proxy_enabled=="1"){
  for(let sec in slice(filter(secList(c),s=>s.enabled!="0"&&s.action=="connection"&&s[".name"]!=v[".name"]),0,10))
   push(rows,[button((child.download_via_proxy_section==sec[".name"]?"✓ ":"")+"Загружать через "+label(sec.label),"childdetour:"+id+":"+sec[".name"])]);
 }
 if(kind=="section_interface")push(rows,[button("Режим опроса и маршрут DNS","dnsform:"+id)]);
 push(rows,[button("‹ Маршрут","edit:"+v[".name"])]);
 return card(kind=="subscription_url"?"Настройки подписки":"Настройки интерфейса",join("\n",lines),rows);
}
function setRouteExtra(input,m){
 let c=cursor(),child=c.get_all("forkop",input.id),key=input.key;
 if(!routeExtras[child?.[".type"]]?.[key])return sections();
 if(child[".type"]=="subscription_url"&&substr(child.url||"",0,1)=="/"&&index(["subscription_update_interval","header"],key)>=0)
  return routeExtraCard(input.id,"Этот параметр применяется только к сетевым подпискам.");
 let text=trim(m.text||""),value=text,good=length(text)>0&&length(text)<=1800;
 if(key=="subscription_update_interval")good=!!match(text,/^[0-9]{1,5}(s|m|h|d)$/)&&int(text)>0;
 else if(key=="include_regex"||key=="exclude_regex"){
  if(good&&length(text)<300)try{require("singbox.urltest").compile(text);}catch(e){good=false;}
  else good=false;
 }else if(key=="header"){
  if(mode=="run"&&!api("deleteMessage",{chat_id:owner,message_id:m.message_id})?.ok)
   return routeExtraCard(input.id,"Сообщение с заголовками не удалилось. Заголовки не изменены.");
  value=split(text,"\n");
  good=good&&!length(filter(value,line=>!match(line,/^[a-zA-Z0-9!#$%&'*+.^_~-]+:[^\r\n]*$/)));
 }else if(key=="override_patch"){
  let patch=parse(text);
  good=good&&type(patch)=="object";
  if(good&&mode=="run"&&!api("deleteMessage",{chat_id:owner,message_id:m.message_id})?.ok)
   return routeExtraCard(input.id,"Не удалось удалить сообщение с JSON. Поле не изменено.");
  if(good)value=sprintf("%J",patch);
 }else if(key=="override_rename"){
  value=split(text,"\n");
  for(let line in value){
   let arrow=index(line,"=>");
   if(arrow<=0){good=false;break;}
   try{require("singbox.urltest").compile(trim(substr(line,0,arrow)));}catch(e){good=false;break;}
  }
 }else if(key=="domain_resolver_dns_server"){
  value=split(text,/[[:space:],]+/);
  good=good&&!length(filter(value,x=>!match(x,/^[a-zA-Z0-9.:\/_\[\]-]+$/)));
 }else good=length(text)<=80&&!match(text,/[[:cntrl:]\/]/);
 if(!good)return routeExtraCard(input.id,"Проверьте значение. Поле не изменено.");
 if(!c.set("forkop",input.id,key,value)||!c.commit("forkop"))die("extra route");
 return routeExtraCard(input.id,"Изменено в черновике.");
}
function jsonItems(id,endpoint){
 let c=cursor(),s=c.get_all("forkop",id),rows=[],lines=[];
 if(s?.[".type"]!="section"||s.action!="connection")return sections();
 let entries=endpoint?filter(items(c,"tunnel"),v=>v.section==id):listOf(s.outbound_jsons);
 for(let i=0;i<min(length(entries),16);i++){
  let raw=endpoint?entries[i].endpoint_json:entries[i],j=parse(raw||"");
  let title=label(j?.tag||(endpoint?entries[i].name||entries[i][".name"]:"Запись "+(i+1)),42);
  push(lines,title+(endpoint?" · "+(entries[i].kind||"wireguard"):""));
  if(!endpoint||entries[i].kind=="json"){
   push(rows,[button("Изменить "+title,"jsoninput:"+id+":"+(endpoint?"e":"o")+":"+i),button("Удалить","jsonremove:"+id+":"+(endpoint?"e":"o")+":"+i)]);
  }
 }
 push(rows,[button(endpoint?"＋ JSON-туннель":"＋ JSON-выход","jsoninput:"+id+":"+(endpoint?"e":"o"))],
  ...(endpoint?[[button("Импорт WireGuard .conf","wgimport:"+id)]]:[]),[button("‹ Маршрут","edit:"+id)]);
 return card(endpoint?"Туннели":"JSON-выходы",join("\n",lines)||"Записей пока нет.",rows);
}
function profileEndpoint(raw){
 let groups={},mode="";
 for(let line in split(raw,"\n")){
  line=trim(line);
  if(!line||substr(line,0,1)=="#"||substr(line,0,1)==";")continue;
  if(line=="[Interface]"||line=="[Peer]"){
   mode=line;
   if(groups[mode])return null;
   groups[mode]={};continue;
  }
  let m=match(line,/^([A-Za-z]+)[[:space:]]*=[[:space:]]*(.+)$/);
  if(!m||!mode||groups[mode][m[1]]!=null)return null;
  groups[mode][m[1]]=trim(m[2]);
 }
 let own=groups["[Interface]"],peer=groups["[Peer]"];
 if(!own||!peer)return null;
 if(length(filter(keys(own),k=>index(["PrivateKey","Address","DNS","MTU","ListenPort"],k)<0))||
    length(filter(keys(peer),k=>index(["PublicKey","PresharedKey","Endpoint","AllowedIPs","PersistentKeepalive"],k)<0)))return null;
 let key=k=>!!match(k||"",/^[A-Za-z0-9+\/]{43}=$/);
 if(!key(own.PrivateKey)||!key(peer.PublicKey)||(peer.PresharedKey&&!key(peer.PresharedKey)))return null;
 let endpoint=match(peer.Endpoint||"",/^(\[[0-9A-Fa-f:]+\]|[a-zA-Z0-9.-]+):([0-9]{1,5})$/);
 let local=validateCidrs(own.Address||""),allowed=validateCidrs(peer.AllowedIPs||"");
 if(!endpoint||int(endpoint[2])<1||int(endpoint[2])>65535||!local||!allowed)return null;
 let host=replace(endpoint[1],/^\[|\]$/g,"");
 let result={type:"wireguard",tag:"wg-"+seq,address:local,private_key:own.PrivateKey,
  peers:[{address:host,port:int(endpoint[2]),public_key:peer.PublicKey,allowed_ips:allowed}]};
 if(peer.PresharedKey)result.peers[0].pre_shared_key=peer.PresharedKey;
 if(own.MTU&&match(own.MTU,/^[0-9]{3,4}$/))result.mtu=int(own.MTU);
 if(peer.PersistentKeepalive&&match(peer.PersistentKeepalive,/^[0-9]{1,4}$/))
  result.peers[0].persistent_keepalive_interval=int(peer.PersistentKeepalive);
 return result;
}
function saveJson(input,m){
 let c=cursor(),s=c.get_all("forkop",input.id),text=trim(m.text||"");
 if(length(text)>3900)return sections("Конфигурация не помещается в одно сообщение Telegram.");
 if(mode=="run"&&!api("deleteMessage",{chat_id:owner,message_id:m.message_id})?.ok)return sections("Сообщение с конфигурацией не удалилось. Изменения не сохранены.");
 let obj=input.kind=="w"?profileEndpoint(text):parse(text);
 if(type(obj)!="object"||!match(obj.type||"",/^[a-zA-Z0-9_-]+$/))return sections("Проверьте формат конфигурации.");
 if(input.kind=="i"){
  if(s?.[".type"]!="server"||s.protocol!="json_inbound")return vpnCard();
  if(type(obj.listen_port)!="int"||obj.listen_port<1||obj.listen_port>65535)return vpnEditor(input.id,"Укажите корректный listen_port.");
  if(!obj.listen)obj.listen=defaultListenAddress();
  if(!require("core.ip").valid_ip(obj.listen))return vpnEditor(input.id,"Укажите допустимый listen.");
  if(!c.set("forkop",input.id,"inbound_json",sprintf("%J",obj))||!c.commit("forkop"))die("inbound json");
  return vpnEditor(input.id,"JSON-вход сохранён в черновике.");
 }
 if(s?.[".type"]!="section"||s.action!="connection"||!match(obj.tag||"",/^[^[:space:][:cntrl:]\/]{1,60}$/))return sections("Укажите тип и уникальный tag без пробелов и косой черты.");
 let endpoint=input.kind!="o",data=sprintf("%J",obj);
 let entries=endpoint?filter(items(c,"tunnel"),x=>x.section==input.id):listOf(s.outbound_jsons);
 for(let i=0;i<length(entries);i++){
  if(input.pos!=null&&i==input.pos)continue;
  if(parse(endpoint?entries[i].endpoint_json||"":entries[i])?.tag==obj.tag)return sections("Этот tag уже используется.");
 }
 if(endpoint){
  let entry=input.pos!=null?entries[input.pos]:null;
  if(input.pos!=null&&(!entry||entry.kind!="json"))return jsonItems(input.id,true);
  let id=entry?.[".name"]||("ep_tg"+seq);
  if(!entry&&(!c.set("forkop",id,"tunnel")||!c.set("forkop",id,"section",input.id)||!c.set("forkop",id,"kind","json")))die("json endpoint");
  if(!c.set("forkop",id,"endpoint_json",data))die("json endpoint");
 }else{
  if(input.pos!=null&&entries[input.pos]==null)return jsonItems(input.id,false);
  if(input.pos!=null)entries[input.pos]=data;else push(entries,data);
  if(!c.set("forkop",input.id,"outbound_jsons",entries))die("json outbound");
 }
 if(!c.commit("forkop"))die("json commit");
 return jsonItems(input.id,endpoint);
}
function advancedForms(op,id,arg,pos,confirmed){
 let c=cursor(),v=c.get_all("forkop",id);
 if(op=="childcfg")return routeExtraCard(id);
 if(op=="childfield"&&routeExtras[v?.[".type"]]?.[arg]){
  if(v[".type"]=="subscription_url"&&substr(v.url||"",0,1)=="/"&&index(["subscription_update_interval","header"],arg)>=0)
   return routeExtraCard(id,"Этот параметр применяется только к сетевым подпискам.");
  editing={routeExtra:{id,key:arg},until:time()+180};
  return card(routeExtras[v[".type"]][arg],arg=="header"?"Пришлите заголовки по одному на строку, например Name: Value. Сообщение будет обработано как секрет.":arg=="override_rename"?"Пришлите правила в формате выражение => замена, по одному на строку.":arg=="override_patch"?"Пришлите один JSON-объект. Бот попробует удалить сообщение.":"Пришлите новое значение.",[[button("Отмена","childcfg:"+id)]]);
 }
 if(op=="childmode"&&v?.[".type"]=="subscription_url"&&index(["all","include","exclude"],arg)>=0){
  if(!c.set("forkop",id,"server_filter_mode",arg)||!c.commit("forkop"))die("subscription");
  return routeExtraCard(id,"Изменено в черновике.");
 }
 if(op=="childdetour"&&v?.[".type"]=="subscription_url"){
  if(substr(v.url||"",0,1)=="/")return routeExtraCard(id,"Файл читается на роутере. Для его загрузки маршрут не нужен.");
  let target=c.get_all("forkop",arg);
  if(target?.action!="connection"||target.enabled=="0"||arg==v.section)return routeExtraCard(id);
  if(!c.set("forkop",id,"download_via_proxy_section",arg)||!c.commit("forkop"))die("subscription");
  return routeExtraCard(id,"Изменено в черновике.");
 }
 if(op=="childtoggle"){
  if(v?.[".type"]=="subscription_url"&&substr(v.url||"",0,1)=="/")return routeExtraCard(id);
  let allowed=v?.[".type"]=="subscription_url"?["subscription_update_enabled","download_via_proxy_enabled","show_dashboard_metadata"]:
   v?.[".type"]=="section_interface"?["domain_resolver_enabled"]:[];
  if(index(allowed,arg)<0)return routeExtraCard(id);
  let defaultOn=index(["subscription_update_enabled","show_dashboard_metadata"],arg)>=0;
  let value=(v[arg]??(defaultOn?"1":"0"))=="1"?"0":"1";
  if(arg=="download_via_proxy_enabled"&&value=="1"&&!v.download_via_proxy_section){
   let target=filter(secList(c),x=>x.enabled!="0"&&x.action=="connection"&&x[".name"]!=v.section)[0];
   if(!target)return routeExtraCard(id,"Для загрузки через VPN нужна другая активная секция подключения.");
   c.set("forkop",id,"download_via_proxy_section",target[".name"]);
  }
  if(!c.set("forkop",id,arg,value)||!c.commit("forkop"))die("route option");
  return routeExtraCard(id,"Изменено в черновике.");
 }
 if(op=="vpnjson"&&v?.[".type"]=="server"&&v.protocol=="json_inbound"){
  editing={jsonInput:{id,kind:"i"},until:time()+180};
  return card("JSON-вход","Пришлите один JSON-объект sing-box с полями type и listen_port. До применения сервер останется в черновике.",[[button("Отмена","vpnedit:"+id)]]);
 }
 if(v?.[".type"]!="section"||v.action!="connection")return sections();
 if(op=="jsonlist")return jsonItems(id,arg=="e");
 if(op=="jsoninput"||op=="wgimport"){
  let kind=op=="wgimport"?"w":arg;
  if(index(["w","e","o"],kind)<0)return sections();
  editing={jsonInput:{id,kind,pos:pos!=null?int(pos):null},until:time()+180};
  return card(kind=="w"?"Импорт WireGuard":"JSON sing-box",
   (kind=="w"?"Пришлите текст .conf, содержащий [Interface] и один [Peer].":"Пришлите один JSON-объект с полями type и tag.")+
   "\nЕсли сообщение содержит ключи, Telegram получит их. Бот попробует удалить сообщение.",[[button("Отмена","jsonlist:"+id+":"+(kind=="o"?"o":"e"))]]);
 }
 if(op=="jsonremove"&&pos!=null){
  let endpoint=arg=="e",i=int(pos);
  if(!confirmed)return ask({formJob:"jsonremove:"+id+":"+arg+":"+pos},"Удалить запись из черновика?");
  if(endpoint){
   let entry=filter(items(c,"tunnel"),x=>x.section==id)[i];
   if(!entry||entry.kind!="json")return jsonItems(id,true);
   if(!c.delete("forkop",entry[".name"]))die("delete tunnel");
  }else{
   let entries=filter(listOf(v.outbound_jsons),(x,n)=>n!=i);
   if(length(entries))c.set("forkop",id,"outbound_jsons",entries);else c.delete("forkop",id,"outbound_jsons");
  }
  if(!c.commit("forkop"))die("delete json");
  return jsonItems(id,endpoint);
 }
 return sections();
}

let tunnelTitles={wireguard:"WireGuard",amneziawg:"AmneziaWG",warp:"WARP",tailscale:"Tailscale","openvpn-client":"OpenVPN",openconnect:"OpenConnect"};
let tunnelFields={
 wireguard:["name","address","private_key","mtu","listen_port"],
 amneziawg:["name","address","private_key","mtu","listen_port","amnezia_options"],
 warp:["name","warp_profile_id","warp_profile_auth_token","warp_profile_private_key","warp_profile_license_key","warp_address","warp_port","warp_keepalive"],
 tailscale:["name","tailscale_hostname","tailscale_auth_key","tailscale_exit_node","tailscale_control_url"],
 "openvpn-client":["name","server","server_port","network","username","password","ca","cert","key"],
 openconnect:["name","server","username","password","flavor","auth_group","ca","cert","key"]
};
let tunnelLabels={
 name:"Имя",address:"Адреса / CIDR",private_key:"Закрытый ключ",mtu:"MTU",listen_port:"Локальный порт",amnezia_options:"Параметры AmneziaWG",
 warp_address:"Сервер WARP",warp_port:"Порт WARP",warp_keepalive:"Keepalive",warp_profile_id:"ID профиля WARP",
 warp_profile_auth_token:"Токен WARP",warp_profile_private_key:"Закрытый ключ WARP",warp_profile_license_key:"Лицензия WARP",
 tailscale_hostname:"Имя узла",tailscale_auth_key:"Ключ Tailscale",tailscale_exit_node:"Выходной узел",tailscale_control_url:"Сервер управления",
 server:"Сервер",server_port:"Порт",network:"Транспорт",username:"Логин",password:"Пароль",flavor:"Вариант OpenConnect",auth_group:"Группа доступа",
 ca:"Сертификат центра",cert:"Сертификат клиента",key:"Ключ клиента",port:"Порт пира",public_key:"Открытый ключ",
 pre_shared_key:"Общий ключ",allowed_ips:"AllowedIPs",persistent_keepalive_interval:"Keepalive"
};
let tunnelSecrets=["private_key","warp_profile_auth_token","warp_profile_private_key","warp_profile_license_key","tailscale_auth_key","password","ca","cert","key","pre_shared_key","amnezia_options"];
let peerFields=["address","port","public_key","pre_shared_key","allowed_ips","persistent_keepalive_interval"];
function nativeTunnel(c,id){
 let t=c.get_all("forkop",id),s=t?.section?c.get_all("forkop",t.section):null;
 return t?.[".type"]=="tunnel"&&s?.[".type"]=="section"&&s.action=="connection"?t:null;
}
function tunnelPeer(c,id){
 let p=c.get_all("forkop",id);
 return p?.[".type"]=="tunnel_peer"&&nativeTunnel(c,p.tunnel)?p:null;
}
function tunnelHome(c,id){
 let s=c.get_all("forkop",id),rows=[];
 if(s?.[".type"]!="section"||s.action!="connection")return sections();
 for(let t in filter(items(c,"tunnel"),v=>v.section==id&&(v.kind||"wireguard")!="json"))
  push(rows,[button((tunnelTitles[t.kind||"wireguard"]||t.kind)+" · "+label(t.name||t[".name"]),"ntedit:"+t[".name"])]);
 push(rows,[button("＋ Туннель","ntnew:"+id)],[button("JSON и импорт WireGuard","jsonlist:"+id+":e")],[button("‹ Маршрут","edit:"+id)]);
 return card("Туннели","Выберите раздел настроек.",rows);
}
function nativeTunnelFields(t){
 let kind=t.kind||"wireguard",fields=tunnelFields[kind]||[];
 if(kind=="openvpn-client"&&parse(t.endpoint_json||"")?.mode=="static_key")
  return filter(fields,k=>index(["username","password","ca","cert","key"],k)<0);
 return fields;
}
function routerMaterialPath(value){
 return match(value||"",/^\/[^[:space:][:cntrl:]]+$/)&&index(value,"..")<0&&fs.stat(value)?.type=="file";
}
function nativeTunnelView(c,id,peer,note){
 let t=peer?tunnelPeer(c,id):nativeTunnel(c,id);
 if(!t)return sections("Туннель или пир не найден.");
 let kind=t.kind||"wireguard",e=parse(t.endpoint_json||"")||{},rows=[],lines=[];
 if(note)push(lines,note,"");
 for(let key in (peer?peerFields:nativeTunnelFields(t))){
  let path=key=="ca"?(kind=="openconnect"?"certificate_authority":"certificate"):key=="cert"?"client_certificate":key=="key"?"client_key":"";
  let value=path?(e.tls?.[path]||e.tls?.[path+"_path"]):t[key]??e[key];
  push(lines,tunnelLabels[key]+": "+(index(tunnelSecrets,key)>=0?(value?"задано":"—"):label(join(", ",listOf(value))||"—",43)));
  let ref=(peer?"npfield:":"ntfield:")+id+":"+key;
  push(rows,[button(tunnelLabels[key],ref)]);
 }
 if(peer)push(rows,[button("Удалить пир","npdel:"+id)],[button("‹ Туннель","ntedit:"+t.tunnel)]);
 else{
  if(kind=="wireguard"||kind=="amneziawg"){
   for(let p in filter(items(c,"tunnel_peer"),x=>x.tunnel==id))
    push(rows,[button("Пир · "+label(p.address||p[".name"]),"npedit:"+p[".name"])]);
   push(rows,[button("＋ Пир","npadd:"+id)]);
  }
  if(kind=="warp")push(rows,[button("Получить профиль WARP","ntwarp:"+id)]);
  if(kind=="tailscale")push(rows,[button((t.tailscale_accept_routes=="0"?"○ ":"✓ ")+"Принимать маршруты","ntflag:"+id+":tailscale_accept_routes")]);
  if(index(["tailscale","openvpn-client","openconnect"],kind)>=0)
   push(rows,[button((t.accept_server_dns=="0"?"○ ":"✓ ")+"Принимать DNS","ntflag:"+id+":accept_server_dns")]);
  if(kind=="openvpn-client")push(rows,[button("Импорт .ovpn","tovpn:"+id)]);
  if(index(["openvpn-client","openconnect"],kind)>=0)push(rows,[button("Дополнительно","tadvanced:"+id)]);
  let detour=kind=="tailscale"?t.tailscale_detour_section:t.detour_section;
  for(let target in slice(filter(secList(c),s=>s.enabled!="0"&&s.action=="connection"&&s[".name"]!=t.section),0,8))
   push(rows,[button((detour==target[".name"]?"✓ ":"")+"Через "+label(target.label||target[".name"]),"ntdetour:"+id+":"+target[".name"])]);
  if(detour)push(rows,[button("Убрать секцию подключения","ntdetour:"+id+":none")]);
  push(rows,[button("Удалить туннель","ntdel:"+id)],[button("‹ Туннели","ntlist:"+t.section)]);
 }
 return card(peer?"Пир WireGuard":(tunnelTitles[kind]||kind)+" · "+(t.name||id),join("\n",lines),rows);
}
function setNativeTunnelField(input,m){
 let c=cursor(),id=input.id,k=input.key,p=input.peer,t=p?tunnelPeer(c,id):nativeTunnel(c,id),text=trim(m.text||"");
 if(!t||index(p?peerFields:nativeTunnelFields(t),k)<0)return sections();
 let fail=msg=>nativeTunnelView(c,id,p,msg),kind=t.kind||"wireguard",val=text;
 if(index(tunnelSecrets,k)>=0&&mode=="run"&&!api("deleteMessage",{chat_id:owner,message_id:m.message_id})?.ok)
  return fail("Telegram не удалил сообщение. Изменения не сохранены.");
 if(k=="amnezia_options")return fail(setAwg(c,t,text)?"Изменено в черновике.":"Проверьте параметры AmneziaWG.");
 let valid=length(text)>0&&length(text)<=3900;
 if(k=="address"&&!p||k=="allowed_ips"){val=validateCidrs(text);valid=!!val;}
 else if(index(["private_key","public_key","pre_shared_key","warp_profile_private_key"],k)>=0)valid=!!match(text,/^[A-Za-z0-9+\/]{43}=$/)&&length(b64dec(text)||"")==32;
 else if(index(["port","mtu","listen_port","warp_port","server_port"],k)>=0){
  valid=!!match(text,/^[0-9]{1,5}$/)&&int(text)>=(k=="mtu"?576:1)&&int(text)<=65535;
  if(k=="server_port")val=int(text);
 }else if(k=="network")valid=index(["tcp","udp"],text)>=0;
 else if(k=="flavor")valid=index(["anyconnect","gp","fortinet","pulse","nc","f5"],text)>=0;
 else if(k=="tailscale_control_url")valid=!!hostOf(text+"/");
 else if(k=="tailscale_auth_key")valid=!!match(text,/^tskey-auth-[a-zA-Z0-9_-]{10,180}$/);
 else if(index(["warp_keepalive","persistent_keepalive_interval"],k)>=0)valid=!!match(text,/^[0-9]{1,5}(-[0-9]{1,5})?$/);
 else if(index(["ca","cert","key"],k)>=0){
  val=replace(text,/\r/g,"");
  valid=routerMaterialPath(val)||vpnTlsMaterial(val,k=="key"?"key":"cert")||
   (kind=="openconnect"&&k=="key"&&!!match(val,/^-----BEGIN ENCRYPTED PRIVATE KEY-----\n[A-Za-z0-9+\/=\n]+\n-----END ENCRYPTED PRIVATE KEY-----$/));
 }
 else if(k=="warp_profile_id"||k=="warp_profile_auth_token"||k=="warp_profile_license_key")
  valid=length(text)>0&&length(text)<=3900&&!match(text,/[[:space:][:cntrl:]]/);
 else if(k=="server"&&kind=="openconnect"){
  val=replace(text,/^https:\/\//i,"");
  let host=match(val,/^(\[[A-Za-z0-9:]+\]|[A-Za-z0-9.-]+)(:([0-9]{1,5}))?(\/[A-Za-z0-9._~\/-]*)?$/);
  valid=!!host&&(!host[3]||(int(host[3])>=1&&int(host[3])<=65535));
 }
 else if(index(["server","address","warp_address","tailscale_hostname","tailscale_exit_node"],k)>=0)valid=!!match(text,/^[a-zA-Z0-9.:\[\]-]{1,253}$/);
 else valid=length(text)>0&&length(text)<=200&&!match(text,/[[:cntrl:]]/)&&(k!="name"||!match(text,/\//));
 if(!valid)return fail("Проверьте формат значения.");
 if(!p&&k!="name"&&index(["openconnect","openvpn-client"],kind)>=0){
  let e=parse(t.endpoint_json||"")||{type:kind};
  if(index(["ca","cert","key"],k)>=0){
   e.tls??={};
   let key=k=="ca"?(kind=="openconnect"?"certificate_authority":"certificate"):k=="cert"?"client_certificate":"client_key";
   if(routerMaterialPath(val)){e.tls[key+"_path"]=val;delete e.tls[key];}
   else{e.tls[key]=split(val,"\n");delete e.tls[key+"_path"];}
  }else{
   e[k]=val;
   if(k=="server"&&kind=="openvpn-client")delete e.servers;
  }
  if(!c.set("forkop",id,"endpoint_json",sprintf("%J",e)))die("tunnel endpoint");
 }else if(!c.set("forkop",id,k,val))die("tunnel option");
 if(!c.commit("forkop"))die("tunnel commit");
 return nativeTunnelView(cursor(),id,p,"Изменено в черновике.");
}
function nativeTunnelAction(op,id,arg,confirmed){
 let c=cursor(),t=nativeTunnel(c,id),s=c.get_all("forkop",id);
 if(op=="ntlist")return tunnelHome(c,id);
 if(op=="ntnew"||op=="ntadd"){
  if(s?.[".type"]!="section"||s.action!="connection")return sections();
  if(op=="ntnew"){
   let rows=[];
   for(let kind,title in tunnelTitles)push(rows,[button(title,"ntadd:"+id+":"+kind)]);
   push(rows,[button("Отмена","ntlist:"+id)]);
   return card("Добавить туннель","Выберите протокол.",rows);
  }
  if(!tunnelTitles[arg])return tunnelHome(c,id);
  let name="tun_"+seq,opts={kind:arg,section:id,name:tunnelTitles[arg]+" "+seq};
  if(arg=="tailscale")opts.tailscale_accept_routes="1";
  if(arg=="openvpn-client")opts.endpoint_json=sprintf("%J",{type:arg,network:"udp"});
  if(arg=="openconnect")opts.endpoint_json=sprintf("%J",{type:arg,flavor:"anyconnect",external_auth_disabled:true});
  if(c.get("forkop",name)||!c.set("forkop",name,"tunnel"))die("tunnel");
  for(let key,val in opts)if(!c.set("forkop",name,key,val))die("tunnel");
  if(!c.commit("forkop"))die("tunnel");
  return nativeTunnelView(cursor(),name,false,"Создано в черновике.");
 }
 let peer=index(["npedit","npfield","npdel"],op)>=0,p=peer?tunnelPeer(c,id):null;
 if(peer?!p:!t)return sections("Запись не найдена.");
 if(op=="ntedit"||op=="npedit")return nativeTunnelView(c,id,peer);
 if(op=="ntfield"||op=="npfield"){
  if(index(peer?peerFields:nativeTunnelFields(t),arg)<0)return sections();
  editing={nativeTunnelInput:{id,key:arg,peer},until:time()+180};
  let message=arg=="amnezia_options"?"Пришлите параметры ключ=значение, по одному на строку.":"Пришлите новое значение.";
  if(index(tunnelSecrets,arg)>=0)message+=" Бот попробует удалить сообщение с данными.";
  return card(tunnelLabels[arg],message,[[button("Отмена",(peer?"npedit:":"ntedit:")+id)]]);
 }
 if(op=="npadd"&&index(["wireguard","amneziawg"],t.kind||"wireguard")>=0){
  let child="peer_"+seq,count=length(filter(items(c,"tunnel_peer"),v=>v.tunnel==id));
  if(count>=12)return nativeTunnelView(c,id,false,"Доступно до 12 пиров.");
  if(c.get("forkop",child)||!c.set("forkop",child,"tunnel_peer")||!c.set("forkop",child,"tunnel",id)||
    !c.set("forkop",child,"order",""+count)||!c.set("forkop",child,"port","51820")||!c.commit("forkop"))die("peer");
  return nativeTunnelView(cursor(),child,true);
 }
 if(op=="ntflag"&&index(["tailscale_accept_routes","accept_server_dns"],arg)>=0){
  if(!c.set("forkop",id,arg,t[arg]=="0"?"1":"0")||!c.commit("forkop"))die("tunnel flag");
  return nativeTunnelView(cursor(),id,false);
 }
 if(op=="ntdetour"){
  let key=(t.kind=="tailscale"?"tailscale_detour_section":"detour_section"),target=c.get_all("forkop",arg);
  if(arg=="none")c.delete("forkop",id,key);
  else if(target?.[".type"]=="section"&&target.action=="connection"&&target.enabled!="0"&&arg!=t.section)
   c.set("forkop",id,key,arg);
  else return nativeTunnelView(c,id,false);
  if(!c.commit("forkop"))die("tunnel detour");
  return nativeTunnelView(cursor(),id,false,"Секция изменена в черновике.");
 }
 if(op=="ntdel"||op=="npdel"){
  if(!confirmed)return ask({nativeTunnelJob:op,id},"Удалить запись из черновика?");
  if(!peer)for(let child in filter(items(c,"tunnel_peer"),v=>v.tunnel==id))if(!c.delete("forkop",child[".name"]))die("peer");
  if(!c.delete("forkop",id)||!c.commit("forkop"))die("delete tunnel");
  return peer?nativeTunnelView(cursor(),p.tunnel,false):tunnelHome(cursor(),t.section);
 }
 if(op=="ntwarp"&&t.kind=="warp"){
  if(!confirmed)return ask({nativeTunnelJob:op,id},"Запросить профиль Cloudflare WARP для этого туннеля?");
  if(mode!="run")return nativeTunnelView(c,id,false);
  let profile=cmd("forkop generate_warp_profile");
  if(!profile?.id||!profile.auth_token||!profile.private_key)return nativeTunnelView(c,id,false,"Не удалось получить профиль WARP.");
  let options={warp_profile_id:profile.id,warp_profile_auth_token:profile.auth_token,warp_profile_private_key:profile.private_key};
  for(let key,val in options)if(!c.set("forkop",id,key,val))die("warp");
  if(!c.commit("forkop"))die("warp");
  return nativeTunnelView(cursor(),id,false,"Профиль записан в черновик.");
 }
 return nativeTunnelView(c,id,peer);
}
let ovpnLimit=131072;
function validTelegramDocumentId(id){
 return type(id)=="string"&&length(id)<=512&&!!match(id,/^[A-Za-z0-9_-]+$/);
}
function telegramDocument(doc,limit){
 if(!doc||!validTelegramDocumentId(doc.file_id)||
    (doc.file_size!=null&&(doc.file_size<1||doc.file_size>limit)))return null;
 let info=api("getFile",{file_id:doc.file_id})?.result;
 let path=info?.file_path||"";
 if(!match(path,/^[A-Za-z0-9_][A-Za-z0-9_.-]*(\/[A-Za-z0-9_][A-Za-z0-9_.-]*)*$/)||
    length(path)>320||index(path,"..")>=0||(info.file_size!=null&&(info.file_size<1||info.file_size>limit)))return null;
 let cfg=tmp+"curl-document";
 let raw=null;
 try{
  write(cfg,'url = "https://api.telegram.org/file/bot'+token+'/'+path+'"\n');
  let stream=fs.popen("curl -fsS --proto '=https' --connect-timeout 5 --max-time 20 --max-filesize "+limit+" --config "+cfg+" 2>/dev/null","r");
  if(stream){
   raw=stream.read("all");
   if(stream.close()!=0)raw=null;
  }
 }catch(e){raw=null;}
 fs.unlink(cfg);
 return length(raw||"")>0&&length(raw)<=limit?raw:null;
}
function telegramOvpn(doc){
 if(!doc||!match(doc.file_name||"",/\.ovpn$/i))return null;
 return telegramDocument(doc,ovpnLimit);
}
function ovpnWords(line){
 let parts=[],word="",quote="",started=false,escape=false;
 for(let i=0;i<length(line);i++){
  let ch=substr(line,i,1);
  if(escape){word+=ch;started=true;escape=false;continue;}
  if(ch=="\\"){escape=true;continue;}
  if(quote){
   if(ch==quote)quote="";else word+=ch;
   continue;
  }
  if(ch=='"'||ch=="'"){quote=ch;started=true;continue;}
  if((ch=="#"||ch==";")&&!started)break;
  if(match(ch,/[[:space:]]/)){
   if(started){push(parts,word);word="";started=false;}
  }else{word+=ch;started=true;}
 }
 if(quote||escape)return null;
 if(started)push(parts,word);
 return parts;
}
function ovpnTransport(value){
 let v=lc(value||"");
 if(match(v,/^udp[46]?$/))return v;
 if(match(v,/^tcp[46]?(-client)?$/))return replace(v,/-client$/,"");
 return null;
}
function ovpnFingerprint(s){
 let v=lc(replace(s||"",/:/g,""));
 return match(v,/^[a-f0-9]{64}$/)?v:null;
}
function ovpnPem(lines,pattern){
 return !!(length(lines||[])&&match(lines[0],pattern)&&match(lines[-1],/^-----END .+-----$/));
}
function ovpnStaticKey(lines){
 let body=join("",slice(lines,1,length(lines)-1));
 return ovpnPem(lines,/^-----BEGIN OpenVPN Static key V1-----$/)&&
  lines[-1]=="-----END OpenVPN Static key V1-----"&&
  length(body)==512&&!!match(body,/^[0-9a-fA-F]+$/);
}
function ipv4MaskLength(value){
 let bytes=iptoarr(value||"");
 if(length(bytes||[])!=4)return -1;
 let count=0,zero=false;
 for(let b in bytes)for(let bit=7;bit>=0;bit--){
  if(b&(1<<bit)){if(zero)return -1;count++;}
  else zero=true;
 }
 return count;
}
function parseOvpn(raw){
 if(!length(raw)||length(raw)>ovpnLimit||match(replace(raw,/[\t\r\n]/g,""),/[[:cntrl:]]/))return {error:"Файл пуст или не является текстовым профилем OpenVPN."};
 if(substr(raw,0,3)==chr(239)+chr(187)+chr(191))raw=substr(raw,3);
 let lines=split(raw,"\n"),blocks={},remotes=[],pendingMaterials={},ignored={},active=null;
 let endpoint={type:"openvpn-client",network:"udp",tls:{remote_certificate_tls:"server"}};
 let tls=endpoint.tls,wrap=null,keyDirection=null,login=false,port="1194",oldCipher=null,
  staticAddresses=[],staticPeer=null,staticPeer6=null,serverPurpose=false;
 let safeLocal=["client","tls-client","nobind","persist-key","persist-tun","verb","mute","resolv-retry","auth-nocache","explicit-exit-notify",
  "ignore-unknown-option","block-outside-dns","persist-remote-ip","connect-retry","connect-retry-max","connect-timeout","script-security","setenv","sndbuf","rcvbuf"];
 let kinds=["ca","cert","key","extra-certs","tls-auth","tls-crypt","tls-crypt-v2","secret","auth-user-pass","peer-fingerprint"];
 for(let i=0;i<length(lines);i++){
  let line=trim(lines[i]),at=i+1;
  let error=message=>({error:message+" Строка "+at+"."});
  if(active){
   if(line=="</"+active+">"){active=null;continue;}
   if(match(line,/^<\/?[A-Za-z][A-Za-z0-9-]*>$/))return error("Встроенный блок закрыт неправильно.");
   if(line)push(blocks[active],line);
   continue;
  }
  let block=match(line,/^<([a-z][a-z0-9-]*)>$/i);
  if(block){
   let tag=lc(block[1]);
   if(index(kinds,tag)<0||blocks[tag])return error("Неподдерживаемый или повторный встроенный блок.");
   active=tag;blocks[tag]=[];continue;
  }
  let parts=ovpnWords(line);
  if(!parts)return error("Проверьте кавычки.");
  if(!length(parts))continue;
  let name=lc(parts[0]),arg=parts[1]||"",arg2=parts[2]||"";
  if(name=="dev"||name=="dev-type"){
   if(!match(arg,/^tun[0-9]*$/i))return error("Поддерживаются профили TUN.");
  }else if(name=="remote"){
   if(length(arg)>253||!match(arg,/^([A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\]|[0-9A-Fa-f:]+)$/)||parts[4])return error("Проверьте адрес remote.");
   let net=parts[3]?ovpnTransport(parts[3]):null;
   if(parts[3]&&!net)return error("Неподдерживаемый транспорт remote.");
   push(remotes,{server:replace(arg,/^\[|\]$/g,""),port:arg2,network:net});
   if(length(remotes)>16)return error("Слишком много адресов remote.");
  }else if(name=="proto"){
   let net=ovpnTransport(arg);if(!net)return error("Неподдерживаемый proto.");endpoint.network=net;
  }else if(name=="port"||name=="rport"){
   if(!match(arg,/^[0-9]{1,5}$/)||int(arg)<1||int(arg)>65535)return error("Проверьте порт.");
   port=arg;
  }else if(name=="remote-random")endpoint.remote_random=true;
  else if(index(["ca","cert","key","extra-certs","tls-auth","tls-crypt","tls-crypt-v2","secret","auth-user-pass"],name)>=0){
   if(arg&&arg!="[inline]")return error("Профиль ссылается на внешний файл. Вложите его содержимое в .ovpn или заполните поле вручную.");
   if(name=="auth-user-pass")login=true;
   else pendingMaterials[name]=true;
   if(index(["tls-auth","secret"],name)>=0&&arg2){if(index(["0","1"],arg2)<0)return error("Проверьте направление ключа.");keyDirection=arg2;}
  }else if(name=="key-direction"){
   if(index(["0","1"],arg)<0)return error("Проверьте key-direction.");
   keyDirection=arg;
  }else if(name=="remote-cert-tls"){
   if(index(["server","none"],arg)<0)return error("Проверьте remote-cert-tls.");
   serverPurpose=arg=="server";tls.remote_certificate_tls=arg;
  }else if(name=="remote-cert-eku"){
   let joined=join(" ",slice(parts,1));
   if(!match(joined,/^(TLS Web Server Authentication|serverAuth|1\.3\.6\.1\.5\.5\.7\.3\.1)$/i))return error("Неподдерживаемая проверка EKU.");
   serverPurpose=true;tls.remote_certificate_tls="server";
  }else if(name=="ns-cert-type"){
   if(arg!="server")return error("Проверьте ns-cert-type.");
   tls.ns_certificate_type="server";
   if(!serverPurpose)tls.remote_certificate_tls="none";
  }else if(name=="ifconfig"){
   let ip=require("core.ip");
   if(!ip.valid_ipv4(arg)||!ip.valid_ipv4(arg2))return error("Проверьте ifconfig.");
   let prefix=ipv4MaskLength(arg2);
   if(prefix>=0&&prefix<31)push(staticAddresses,arg+"/"+prefix);
   else{push(staticAddresses,arg+"/32");staticPeer=arg2;}
  }else if(name=="ifconfig-ipv6"){
   let ip=require("core.ip"),address=index(arg,"/")>=0?arg:arg+"/128";
   if(!ip.valid_ip_cidr(address)||!ip.valid_ipv6(split(address,"/")[0])||(arg2&&!ip.valid_ipv6(arg2)))return error("Проверьте ifconfig-ipv6.");
   push(staticAddresses,address);staticPeer6=arg2||null;
  }else if(name=="verify-x509-name"){
   let typeName=arg2||"subject";
   if(!arg||index(["subject","name","name-prefix"],typeName)<0)return error("Проверьте verify-x509-name.");
   tls.server_name=arg;tls.server_name_type=typeName;
  }else if(name=="peer-fingerprint"){
   let fingerprints=map(slice(parts,1),ovpnFingerprint);
   if(!length(fingerprints)||index(fingerprints,null)>=0)return error("Нужны отпечатки SHA-256.");
   tls.peer_fingerprint=[...(tls.peer_fingerprint||[]),...fingerprints];
  }else if(name=="tls-version-min"){
   if(!match(arg,/^1\.[0-3]$/)||arg2)return error("Проверьте tls-version-min.");
   tls.version_min=arg;
  }else if(name=="tls-cert-profile"||name=="tls-cipher"){
   if(!arg||arg2)return error("Проверьте параметр TLS.");
   tls[name=="tls-cert-profile"?"certificate_profile":"cipher"]=arg;
  }else if(name=="data-ciphers"||name=="ncp-ciphers"){
   if(!match(arg,/^[A-Za-z0-9:_-]+$/))return error("Проверьте список шифров.");
   endpoint.data_ciphers=split(arg,":");
  }else if(index(["cipher","data-ciphers-fallback","auth"],name)>=0){
   if(!match(arg,/^[A-Za-z0-9_-]+$/))return error("Проверьте имя алгоритма.");
   if(name=="cipher")oldCipher=arg;
   else endpoint[name=="auth"?"auth":"data_ciphers_fallback"]=arg;
  }else if(index(["tun-mtu","mssfix","ping","ping-restart","keepalive","reneg-sec","fragment"],name)>=0){
   if(!match(arg,/^[0-9]{1,6}$/)||((arg2||name=="keepalive")&&(name!="keepalive"||!match(arg2,/^[0-9]{1,6}$/))))return error("Неподдерживаемое числовое значение.");
   let n=int(arg);
   if(name=="tun-mtu"||name=="fragment"){if(n<1||n>65535)return error("Число вне допустимого диапазона.");endpoint[name=="tun-mtu"?"mtu":"fragment"]=n;}
   else if(name=="mssfix"){if(n)endpoint.mss_fix=n;else endpoint.mss_fix_disabled=true;}
   else if(name=="ping"||name=="keepalive"){if(n)endpoint.ping_interval=n+"s";if(name=="keepalive"&&int(arg2)>0)endpoint.ping_restart=int(arg2)+"s";}
   else if(name=="ping-restart"){if(n)endpoint.ping_restart=n+"s";else endpoint.ping_restart_disabled=true;}
   else {if(n)endpoint.renegotiate_interval=n+"s";else endpoint.renegotiate_disabled=true;}
  }else if(name=="allow-compression"){
   if(index(["no","yes","asym"],arg)<0)return error("Проверьте allow-compression.");endpoint.allow_compression=arg;
  }else if(name=="compress"||name=="comp-lzo"){
   if(name=="comp-lzo"&&index(["yes","no","adaptive"],arg||"adaptive")>=0)endpoint.compression_lzo=arg||"adaptive";
   else if(name=="compress"&&index(["stub","stub-v2","lz4","lz4-v2"],arg||"stub")>=0)endpoint.compression=arg||"stub";
   else return error("Неподдерживаемое сжатие.");
  }else if(index(safeLocal,name)>=0){
   if(name=="script-security"&&index(["0","1"],arg)<0)return error("Профиль разрешает запуск внешних скриптов.");
   if(index(["client","tls-client"],name)<0)ignored[name]=true;
  }else return error("Профиль содержит неподдерживаемую директиву"+(match(name,/^[a-z0-9-]{1,40}$/)?" «"+name+"»":"")+".");
 }
 if(active)return {error:"Незакрытый встроенный блок."};
 if(!length(remotes))return {error:"В профиле нет remote."};
 for(let name in keys(pendingMaterials))if(!length(blocks[name]||[]))return {error:"Отсутствует встроенный блок "+name+"."};
 if(blocks.ca&&!ovpnPem(blocks.ca,/^-----BEGIN CERTIFICATE-----$/))return {error:"В блоке ca ожидается сертификат PEM."};
 if(blocks.cert&&!ovpnPem(blocks.cert,/^-----BEGIN CERTIFICATE-----$/))return {error:"В блоке cert ожидается сертификат PEM."};
 if(blocks["extra-certs"]&&!ovpnPem(blocks["extra-certs"],/^-----BEGIN CERTIFICATE-----$/))return {error:"Проверьте extra-certs."};
 if(blocks.key&&!ovpnPem(blocks.key,/^-----BEGIN ((RSA|EC) )?PRIVATE KEY-----$/))return {error:"Нужен незашифрованный ключ клиента в PEM."};
 if(!blocks.cert!=!blocks.key)return {error:"Сертификат и ключ клиента должны быть указаны вместе."};
 if(blocks.ca)tls.certificate=blocks.ca;
 if(blocks.cert)tls.client_certificate=[...blocks.cert,...(blocks["extra-certs"]||[])];
 if(blocks.key)tls.client_key=blocks.key;
 if(blocks["peer-fingerprint"]){
  let pins=map(blocks["peer-fingerprint"],ovpnFingerprint);
  if(!length(pins)||index(pins,null)>=0)return {error:"Проверьте отпечатки SHA-256."};
  tls.peer_fingerprint=[...(tls.peer_fingerprint||[]),...pins];
 }
 if(!blocks.secret&&!tls.certificate&&!length(tls.peer_fingerprint||[]))return {error:"Укажите встроенный CA или отпечаток SHA-256 сервера."};
 for(let key in ["tls-auth","tls-crypt","tls-crypt-v2"])if(blocks[key]){
  if(wrap)return {error:"Указано несколько режимов защиты управляющего канала."};
  let marker=key=="tls-crypt-v2"?/^-----BEGIN OpenVPN tls-crypt-v2 client key-----$/:/^-----BEGIN OpenVPN Static key V1-----$/;
  if(!ovpnPem(blocks[key],marker))return {error:"Проверьте встроенный ключ "+key+"."};
  wrap={type:replace(key,/-/g,"_"),key:blocks[key]};
  if(key=="tls-auth"&&keyDirection!=null)wrap.direction=keyDirection=="1"?"client":"server";
 }
 if(wrap)tls.control_wrap=wrap;
 let servers=[];
 for(let r in remotes){
  let p=r.port||port;
  if(!match(p,/^[0-9]{1,5}$/)||int(p)<1||int(p)>65535)return {error:"Один из портов remote указан неверно."};
  let host=r.server;
  if(index(host,":")>=0&&!require("core.ip").valid_ipv6(host))return {error:"Некорректный IPv6 в remote."};
  let item={server:host,server_port:int(p)};
  if(r.network)item.network=r.network;
  push(servers,item);
 }
 if(length(servers)==1&&!servers[0].network){endpoint.server=servers[0].server;endpoint.server_port=servers[0].server_port;}
 else endpoint.servers=servers;
 if(blocks.secret){
  if(!ovpnStaticKey(blocks.secret)||!length(staticAddresses))return {error:"Статический ключ требует корректный блок secret и адреса ifconfig."};
  if(tls.certificate||tls.client_certificate||tls.client_key||tls.control_wrap||login||blocks["auth-user-pass"])return {error:"Статический ключ нельзя объединить с настройками TLS или логином."};
  if(oldCipher&&match(oldCipher,/-(GCM|POLY1305)$/i))return {error:"Для статического ключа нужен совместимый CBC-шифр."};
  endpoint.mode="static_key";endpoint.static_key=blocks.secret;endpoint.cipher=oldCipher||"BF-CBC";endpoint.address=staticAddresses;
  if(keyDirection!=null)endpoint.key_direction=keyDirection=="1"?"client":"server";
  if(staticPeer)endpoint.peer_address=staticPeer;
  if(staticPeer6)endpoint.peer_address_ipv6=staticPeer6;
  for(let k in ["tls","data_ciphers","data_ciphers_fallback","compression","compression_lzo","allow_compression","renegotiate_interval","renegotiate_disabled"])delete endpoint[k];
  return {endpoint,login:false,remotes:length(servers),ignored:keys(ignored)};
 }
 if(oldCipher&&!endpoint.data_ciphers_fallback)endpoint.data_ciphers_fallback=oldCipher;
 if(blocks["auth-user-pass"]){
  let a=blocks["auth-user-pass"];
  if(length(a)!=2)return {error:"Встроенный auth-user-pass должен содержать логин и пароль."};
  endpoint.username=a[0];endpoint.password=a[1];
 }
 return {endpoint,login:login||!!blocks["auth-user-pass"],remotes:length(servers),ignored:keys(ignored)};
}
function importOvpn(id,m){
 let c=cursor(),t=nativeTunnel(c,id);
 if(t?.kind!="openvpn-client")return sections("Туннель OpenVPN не найден.");
 let raw=m.document?telegramOvpn(m.document):trim(m.text||"");
 if(!raw)return nativeTunnelView(c,id,false,"Не удалось получить профиль. Отправьте .ovpn как файл размером до 128 КиБ.");
 if(mode=="run"&&!api("deleteMessage",{chat_id:owner,message_id:m.message_id})?.ok)
  return nativeTunnelView(c,id,false,"Telegram не удалил сообщение. Профиль не импортирован.");
 let result=parseOvpn(raw);
 if(!result.endpoint)return nativeTunnelView(c,id,false,result.error);
 let note="Серверов: "+result.remotes+"\nТранспорт: "+uc(result.endpoint.network)+"\nПроверка сервера: "+
  (result.endpoint.mode=="static_key"?"статический ключ":result.endpoint.tls?.certificate?"сертификат CA":"отпечаток SHA-256");
 if(result.login&&!result.endpoint.username)note+="\nПосле импорта введите логин и пароль в редакторе.";
 if(length(result.ignored))note+="\nЛокальные параметры клиента пропущены: "+join(", ",result.ignored)+".";
 return ask({ovpnJob:id,endpoint:result.endpoint},"Заменить параметры туннеля данными из профиля в черновике?\n\n"+note);
}
function commitOvpn(a){
 let c=cursor(),t=nativeTunnel(c,a.ovpnJob);
 if(t?.kind!="openvpn-client"||a.endpoint?.type!="openvpn-client")return sections();
 if(!c.set("forkop",a.ovpnJob,"endpoint_json",sprintf("%J",a.endpoint))||!c.commit("forkop"))die("openvpn profile");
 return nativeTunnelView(cursor(),a.ovpnJob,false,"Профиль импортирован в черновик.");
}
let advancedTunnelValues={
 "openvpn-client":{
  ovpn_mode:["Режим OpenVPN","root",["tls","static_key"]],
  static_key:["Статический ключ","root","staticmaterial",true],
  key_direction:["Направление статического ключа","root",["client","server"]],
  static_cipher:["Шифр статического ключа","root",["AES-256-CBC","AES-192-CBC","AES-128-CBC","CAMELLIA-256-CBC","CAMELLIA-128-CBC","BF-CBC","NONE"]],
  address:["Адреса туннеля","root","cidrs"],peer_address:["IPv4 пира","root","ipv4"],
  peer_address_ipv6:["IPv6 пира","root","ipv6"],
  servers:["Список серверов","root","remotes"],
  server_name:["Имя сертификата сервера","tls","plain"],server_name_type:["Способ проверки имени","tls",["subject","name","name-prefix"]],
  verify_purpose:["Назначение сертификата сервера","tls",["server","ns","none"]],
  peer_fingerprint:["Отпечатки SHA-256","tls","pins"],version_min:["Минимальный TLS","tls",["1.2","1.3"]],
  tls_cipher:["Шифры TLS","tls","plain"],
  certificate_profile:["Профиль сертификата","tls",["legacy","preferred","suiteb"]],
  data_ciphers:["Шифры канала","root","ciphers"],data_ciphers_fallback:["Резервный шифр","root","algorithm"],auth:["Алгоритм аутентификации","root","algorithm"],
  ovpn_compression:["Сжатие OpenVPN","root",["off","stub","stub-v2","lz4","lz4-v2","lzo-no","lzo-yes","lzo-adaptive"]],
  remote_random:["Перемешивать адреса","root","flag"],mtu:["MTU","root","mtu"],fragment:["Размер фрагмента UDP","root","fragment"],mss_fix:["MSS (0 — выключить)","root","integer-zero"],
  ping_interval:["Интервал ping, с","root","duration"],ping_restart:["Тайм-аут ping (0 — выключить)","root","duration-zero"],renegotiate_interval:["Интервал смены ключа (0 — выключить)","root","duration-zero"],
  wrap_type:["Защита управляющего канала","wrap",["tls_auth","tls_crypt","tls_crypt_v2"]],
  wrap_direction:["Направление tls-auth","wrap",["client","server"]],wrap_key:["Ключ управляющего канала","wrap","wrapkey",true]
 },
 openconnect:{
  server_name:["SNI","tls","plain"],peer_fingerprint:["Отпечатки TLS","tls","ocpins"],
  system_trust_disabled:["Только указанный CA или отпечаток","tls","flag"],client_key_password:["Пароль закрытого ключа","tls","plain",true],
  insecure:["Не проверять сертификат сервера","tls","flag"],
  allow_insecure_crypto:["Разрешить устаревшее шифрование","root","flag"],
  browser_signin:["Вход через браузер","root","flag"],
  oc_compression:["Сжатие OpenConnect","root",["default","off","all"]],
  no_udp:["Отключить UDP","root","flag"],ipv6_disabled:["Отключить IPv6","root","flag"],pfs:["Требовать PFS","root","flag"],
  reported_os:["ОС клиента","root",["linux-64","linux","win","mac-intel","android","apple-ios"]],
  version:["Версия клиента","root","plain"],local_hostname:["Локальное имя","root","plain"],user_agent:["User-Agent","root","plain"],
  mtu:["MTU","root","integer"],base_mtu:["Базовый MTU","root","integer"],dpd_interval:["Интервал DPD, с","root","duration"],
  cookie:["Cookie входа","root","plain",true],form_entries:["Поля формы входа","root","forms",true],
  token_mode:["Режим токена","token",["totp","stoken","oidc"]],token_secret:["Секрет токена","token","plain",true],
  token_pin:["PIN токена","token","plain",true],token_password:["Пароль токена","token","plain",true],
  token_device_id:["ID устройства токена","token","plain",true]
 }
};
function advancedStore(e,path,create){
 if(path=="tls"){if(create)e.tls??={};return e.tls;}
 if(path=="wrap"){if(create){e.tls??={};e.tls.control_wrap??={};}return e.tls?.control_wrap;}
 if(path=="token"){if(create)e.token??={};return e.token;}
 return e;
}
function actualAdvancedKey(k){
 return ({static_cipher:"cipher",tls_cipher:"cipher"})[k]||replace(k,/^(token_|wrap_)/,"");
}
function advancedFieldNames(t,e){
 let fields=advancedTunnelValues[t.kind],names=keys(fields||{});
 if(t.kind!="openvpn-client")return names;
 let staticFields=["static_key","key_direction","static_cipher","address","peer_address","peer_address_ipv6"];
 let tlsOnly=["data_ciphers","data_ciphers_fallback","auth","renegotiate_interval"];
 return filter(names,k=>e.mode=="static_key"?
  fields[k][1]!="tls"&&fields[k][1]!="wrap"&&index(tlsOnly,k)<0:
  index(staticFields,k)<0);
}
function advancedDisabledKey(key){
 return ({mss_fix:"mss_fix_disabled",ping_restart:"ping_restart_disabled",renegotiate_interval:"renegotiate_disabled"})[key];
}
function advancedValue(e,f,key){
 let fields=advancedStore(e,f[1],false),k=actualAdvancedKey(key);
 if(key=="ovpn_mode")return e.mode=="static_key"?"static_key":"tls";
 if(key=="verify_purpose")return e.tls?.remote_certificate_tls=="none"?(e.tls?.ns_certificate_type=="server"?"ns":"none"):"server";
 if(key=="ovpn_compression")return e.compression_lzo?"lzo-"+e.compression_lzo:e.compression||"off";
 if(key=="oc_compression")return e.compression_disabled?"off":e.compression_mode=="all"?"all":"default";
 if(key=="browser_signin")return e.external_auth_disabled!==true;
 let disabled=advancedDisabledKey(k);
 if(disabled&&fields?.[disabled])return "0";
 return fields?.[k]??fields?.[k+"_path"];
}
function writeAdvancedSpecial(e,key,value,clear){
 if(key=="ovpn_mode"){
  let wanted=clear?"tls":value;
  if(wanted=="static_key"){
   if(e.mode!="static_key"){
    for(let k in ["tls","username","password","data_ciphers","data_ciphers_fallback","auth","renegotiate_interval","renegotiate_disabled"])delete e[k];
    e.mode="static_key";
   }
  }else if(e.mode=="static_key"){
   for(let k in ["mode","static_key","static_key_path","key_direction","cipher","address","peer_address","peer_address_ipv6"])delete e[k];
   e.tls={};
  }
  return true;
 }
 if(key=="verify_purpose"){
  e.tls??={};delete e.tls.remote_certificate_tls;delete e.tls.ns_certificate_type;
  if(!clear&&value!="server"){e.tls.remote_certificate_tls="none";if(value=="ns")e.tls.ns_certificate_type="server";}
  return true;
 }
 if(key=="ovpn_compression"){
  delete e.compression;delete e.compression_lzo;delete e.allow_compression;
  if(!clear&&value!="off"){
   if(substr(value,0,4)=="lzo-")e.compression_lzo=substr(value,4);
   else e.compression=value;
   if(index(["lz4","lz4-v2","lzo-yes","lzo-adaptive"],value)>=0)e.allow_compression="asym";
  }
  return true;
 }
 if(key=="oc_compression"){
  delete e.compression_disabled;delete e.compression_mode;
  if(!clear&&value=="off")e.compression_disabled=true;
  if(!clear&&value=="all")e.compression_mode="all";
  return true;
 }
 if(key=="browser_signin"){
  if(clear||!value)e.external_auth_disabled=true;else delete e.external_auth_disabled;
  return true;
 }
 let disabled=advancedDisabledKey(key);
 if(disabled){
  delete e[key];delete e[disabled];
  if(!clear){
   if(value==0||value=="0s")e[disabled]=true;else e[key]=value;
  }
  return true;
 }
 return false;
}
function advancedTunnelCard(id,page,note){
 let t=nativeTunnel(cursor(),id),fields=advancedTunnelValues[t?.kind];
 if(!fields)return sections();
 let e=parse(t.endpoint_json||"")||{},enabled=advancedFieldNames(t,e),start=max(0,int(page||0)*8),rows=[],lines=[];
 if(start>=length(enabled))start=0;
 if(note)push(lines,note,"");
 for(let key in slice(enabled,start,start+8)){
  let f=fields[key],value=advancedValue(e,f,key);
  let display=f[3]?(value?"задано":"—"):f[2]=="flag"?(value?"включено":"выключено"):
   value==null?"—":label(join(", ",listOf(value)),45);
  push(lines,f[0]+": "+display);
  push(rows,[button(f[0],"tadvfield:"+id+":"+key)]);
 }
 let nav=[];
 if(start>0)push(nav,button("‹ Назад","tadvanced:"+id+":"+(int(start/8)-1)));
 if(start+8<length(enabled))push(nav,button("Далее ›","tadvanced:"+id+":"+(int(start/8)+1)));
 if(length(nav))push(rows,nav);
 push(rows,[button("‹ Туннель","ntedit:"+id)]);
 return card("Дополнительно · "+(t.kind=="openvpn-client"?"OpenVPN":"OpenConnect"),join("\n",lines),rows);
}
function setAdvancedTunnel(input,m,choice,clear){
 let c=cursor(),t=nativeTunnel(c,input.id),f=advancedTunnelValues[t?.kind]?.[input.key],text=trim(m?.text||"");
 if(!f)return sections();
 let e=parse(t.endpoint_json||"")||{type:t.kind},key=actualAdvancedKey(input.key),path=f[1],typeName=f[2];
 if(index(advancedFieldNames(t,e),input.key)<0)return advancedTunnelCard(input.id,0,"Параметр недоступен в выбранном режиме.");
 let fields=advancedStore(e,path,!clear),value=text,good=length(text)>0&&length(text)<=3900;
 let fail=msg=>advancedTunnelCard(input.id,0,msg);
 if(f[3]&&!clear&&choice==null&&mode=="run"&&!api("deleteMessage",{chat_id:owner,message_id:m.message_id})?.ok)
  return fail("Telegram не удалил сообщение. Изменения не сохранены.");
 if(clear){
  if(!writeAdvancedSpecial(e,input.key,null,true)&&fields){delete fields[key];if(typeName=="staticmaterial"||typeName=="wrapkey")delete fields[key+"_path"];}
  if(path=="token"&&(!e.token?.mode||!length(keys(e.token))))delete e.token;
  if(path=="wrap"&&e.tls?.control_wrap&&(!e.tls.control_wrap.type||!length(keys(e.tls.control_wrap))))delete e.tls.control_wrap;
 }else{
  if(type(typeName)=="array"){
   good=!!match(choice||"",/^[0-9]+$/)&&int(choice)<length(typeName);
   if(good)value=typeName[int(choice)];
  }else if(typeName=="flag"){value=!advancedValue(e,f,input.key);good=true;}
  else if(index(["integer","duration","integer-zero","duration-zero","mtu","fragment"],typeName)>=0){
   let duration=substr(typeName,0,8)=="duration",minimum=index(["integer-zero","duration-zero"],typeName)>=0?0:typeName=="mtu"?576:typeName=="fragment"?68:1;
   good=!!match(text,/^[0-9]{1,6}$/)&&int(text)>=minimum&&(duration||int(text)<=65535)&&
    (typeName!="fragment"||e.network!="tcp");
   value=duration?int(text)+"s":int(text);
  }else if(typeName=="cidrs"){
   value=validateCidrs(text);good=!!value;
  }else if(typeName=="ipv4"||typeName=="ipv6"){
   good=typeName=="ipv4"?!!require("core.ip").valid_ipv4(text):!!require("core.ip").valid_ipv6(text);
  }else if(typeName=="pins"||typeName=="ocpins"){
   let pins=split(text,/[[:space:],]+/);
   value=[];
   for(let p in pins){
    let pin=typeName=="pins"?ovpnFingerprint(p):
     match(p,/^pin-sha256:[A-Za-z0-9+\/]{43}=?$/)?p:
     match(p,/^sha256:[0-9a-f]{64}$/i)||match(p,/^sha1:[0-9a-f]{40}$/i)?lc(p):null;
    if(!pin){good=false;break;}
    push(value,pin);
   }
   good=good&&length(value)>0&&length(value)<=10;
  }else if(typeName=="ciphers"){good=!!match(text,/^[A-Za-z0-9_-]+([:, ]+[A-Za-z0-9_-]+)*$/);value=split(text,/[:, ]+/);}
  else if(typeName=="algorithm")good=!!match(text,/^[A-Za-z0-9_-]{1,80}$/);
  else if(typeName=="wrapkey"||typeName=="staticmaterial"){
   value=split(replace(text,/\r/g,""),"\n");
   let marker=fields.type=="tls_crypt_v2"?/^-----BEGIN OpenVPN tls-crypt-v2 client key-----$/:/^-----BEGIN OpenVPN Static key V1-----$/;
   good=(typeName=="staticmaterial"||!!fields.type)&&(routerMaterialPath(text)||
    (typeName=="staticmaterial"?ovpnStaticKey(value):ovpnPem(value,marker)));
   if(good&&routerMaterialPath(text))value=text;
  }else if(typeName=="remotes"){
   value=[];
   for(let line in split(text,"\n")){
    let m=match(trim(line),/^(?:(udp[46]?|tcp[46]?):\/\/)?(\[[a-fA-F0-9:]+\]|[A-Za-z0-9.-]+):([0-9]{1,5})$/);
    if(!m||int(m[3])<1||int(m[3])>65535){good=false;break;}
    let host=replace(m[2],/^\[|\]$/g,"");
    if(index(host,":")>=0&&!require("core.ip").valid_ipv6(host)){good=false;break;}
    let item={server:host,server_port:int(m[3])};
    if(m[1])item.network=m[1];
    push(value,item);
   }
   good=good&&length(value)>0&&length(value)<=16;
   if(good){delete e.server;delete e.server_port;}
  }else if(typeName=="forms"){
   value=[];
   for(let line in split(text,"\n")){
    let parts=match(line,/^([^:=]+):([^=]+)=(.*)$/);
    if(!parts){good=false;break;}
    push(value,{form_id:trim(parts[1]),name:trim(parts[2]),value:parts[3]});
   }
   good=good&&length(value)<=15;
  }else good=good&&!match(text,/[[:cntrl:]]/);
  if(!good)return fail("Проверьте формат значения.");
  if(path=="token"){
   if(key!="mode"&&!fields.mode)return fail("Сначала выберите режим токена.");
   if(key=="mode"&&fields.mode!=value){fields={};e.token=fields;}
   if(key=="secret"&&fields.mode=="totp"&&!match(value,/^otpauth:\/\//i))
    value=replace(uc(replace(value,/[[:space:]]+/g,"")),/^BASE32:/,"base32:");
  }
  if(path=="wrap"){
   if(key=="type"&&fields.type!=value){fields={};e.tls.control_wrap=fields;}
   if(key=="direction"&&fields.type!="tls_auth")return fail("Направление задаётся только для tls-auth.");
  }
  if(!writeAdvancedSpecial(e,input.key,value,false)){
   if(typeName=="wrapkey"||typeName=="staticmaterial"){
    if(type(value)=="string"){fields[key+"_path"]=value;delete fields[key];}
    else{fields[key]=value;delete fields[key+"_path"];}
   }else fields[key]=value;
  }
 }
 if(!c.set("forkop",input.id,"endpoint_json",sprintf("%J",e))||!c.commit("forkop"))die("advanced tunnel");
 return advancedTunnelCard(input.id,0,"Изменено в черновике.");
}
function openAdvancedField(id,key){
 let t=nativeTunnel(cursor(),id),f=advancedTunnelValues[t?.kind]?.[key];
 if(!f)return sections();
 if(index(advancedFieldNames(t,parse(t.endpoint_json||"")||{}),key)<0)return advancedTunnelCard(id);
 let rows=[];
 if(f[2]=="flag")return setAdvancedTunnel({id,key},null,null,false);
 if(type(f[2])=="array"){
  for(let i=0;i<length(f[2]);i++)push(rows,[button(f[2][i],"tadvpick:"+id+":"+key+":"+i)]);
 }else editing={advancedTunnelInput:{id,key},until:time()+180};
 let note=type(f[2])=="array"?"Выберите значение.":f[2]=="forms"?"Пришлите поля в виде form_id:name=value, по одному на строку.":
  f[2]=="remotes"?"Пришлите адреса в виде сервер:порт или tcp://сервер:порт, по одному на строку.":"Пришлите новое значение.";
 if(f[3])note+=" Бот попробует удалить сообщение.";
 push(rows,[button("Очистить в черновике","tadvclear:"+id+":"+key)],[button("‹ Дополнительно","tadvanced:"+id)]);
 return card(f[0],note,rows);
}
let configUploadLimit=1024*1024;
let configTypeLabels={
 settings:"Общие настройки",section:"Секции",server:"VPN-серверы",server_client:"Клиенты",
 subscription_url:"Подписки",connection_link:"URI подключения",section_interface:"Интерфейсы",
 tunnel:"Туннели",tunnel_peer:"Пиры",urltest:"URLTest",fallback_group:"Fallback",fallback_level:"Уровни Fallback"
};
function backupPanel(note){
 return card("Резервная копия Forkop",note||"Скачайте действующую конфигурацию или загрузите копию для сравнения с рабочими настройками.",[
  [button("Скачать конфигурацию","configexport"),button("Импорт файла","configupload")],
  [button("‹ Компоненты","components")],back()]);
}
function comparableSection(v){
 let section={};
 for(let k in sort(keys(v)))if(k!=".index"&&k!=".anonymous")section[k]=v[k];
 return sprintf("%J",section);
}
function configChanges(old,newConfig){
 let summary={},before={},after={};
 for(let v in old.sections)before[v[".name"]]=v;
 for(let v in newConfig.sections)after[v[".name"]]=v;
 let count=function(typeName,key){summary[typeName]??={added:0,removed:0,changed:0};summary[typeName][key]++;};
 for(let id,v in after){
  let old=before[id];
  if(!old)count(v[".type"],"added");
  else if(old[".type"]!=v[".type"]){
   count(old[".type"],"removed");count(v[".type"],"added");
  }else if(comparableSection(old)!=comparableSection(v))count(v[".type"],"changed");
 }
 for(let id,v in before)if(!after[id])count(v[".type"],"removed");
 let order=model=>map(filter(model.sections,v=>v[".type"]=="section"),v=>v[".name"]);
 let reordered=sprintf("%J",order(old))!=sprintf("%J",order(newConfig));
 let lines=[];
 for(let key,v in summary)
  push(lines,(configTypeLabels[key]||"Записи конфигурации")+" · добавлено "+v.added+", изменено "+v.changed+", удалено "+v.removed);
 if(reordered)push(lines,"Порядок секций отличается.");
 return lines;
}
function prepareConfigImport(raw){
 if(!length(raw)||length(raw)>configUploadLimit||match(replace(raw,/[\t\r\n]/g,""),/[[:cntrl:]]/))return {error:"Файл пуст, слишком большой или не является текстовой конфигурацией UCI."};
 let migration=require("config.migration"),folder=(mode=="test"?work:tmp)+"uci-import/",file=folder+"forkop",delta=folder+"delta";
 if(!fs.stat(folder))fs.mkdir(folder,0700);
 if(!fs.stat(delta))fs.mkdir(delta,0700);
 let result;
 try{
  write(file,raw);
  let liveModel=migration.read_file(live).model,loaded=migration.read_file(file).model;
  if(!liveModel||!loaded||length(filter(loaded.sections,v=>v[".type"]=="settings"&&v[".name"]=="settings"))!=1||
     length(filter(loaded.sections,v=>v[".type"]=="settings"))!=1)
   die("schema");
  let decision=migration.decide(loaded);
  if(decision.result=="reset")result={error:"Версия конфигурации не поддерживается установленным Forkop. Допустимая минимальная версия "+migration.MIN_CONFIG_VERSION+", установленная "+migration.TARGET_CONFIG_VERSION+"."};
  else{
   let migrated=migration.migrate(loaded,decision.from);
   if(!migrated.model)die("migration");
   let c=uci.cursor(folder,delta);
   if(!c.load("forkop"))die("load");
   let changes=migration.changes(loaded,migrated.model);
   if(length(changes)){
    let created={};
    if(migration.apply(c,changes,created)!=null)die("stage");
    for(let i=0;i<length(migrated.model.sections);i++){
     let id=migrated.model.sections[i][".name"];
     if(!c.reorder("forkop",created[id]||id,i))die("order");
    }
    if(!c.commit("forkop"))die("commit");
   }
   let output=fs.readfile(file),verified=migration.read_file(file).model;
   if(!output||length(output)>configUploadLimit||!verified||migration.decide(verified).result!="current")die("prepared config");
   result={data:output,lines:configChanges(liveModel,verified),from:decision.from,to:migration.TARGET_CONFIG_VERSION,warnings:length(migrated.warnings||[])};
  }
 }catch(e){if(!result)result={error:"Forkop не смог прочитать или подготовить конфигурацию. Черновик сохранён."};}
 fs.unlink(file);fs.unlink(file+".new");
 return result;
}
function importConfigMessage(m){
 let labelName=m.document?.file_name||"";
 if(!match(labelName,/^(forkop|[A-Za-z0-9._ -]{1,120}\.(conf|uci))$/i))
  return backupPanel("Пришлите файл forkop, .conf или .uci размером до 1 МиБ.");
 let raw=telegramDocument(m.document,configUploadLimit);
 if(!raw)return backupPanel("Не удалось скачать файл. Проверьте размер и попробуйте ещё раз.");
 if(!api("deleteMessage",{chat_id:owner,message_id:m.message_id})?.ok)
  return backupPanel("Telegram не удалил сообщение с конфигурацией. Импорт отменён. Удалите файл из чата вручную.");
 let preview=prepareConfigImport(raw);
 if(preview.error)return backupPanel(preview.error);
 if(!length(preview.lines))return backupPanel("Файл совпадает с действующей конфигурацией.");
 let current=fs.readfile(live),oldDraft=fs.readfile(draft);
 let notes=["Файл Forkop "+preview.from+(preview.to!=preview.from?" → "+preview.to:""),...preview.lines];
 if(preview.warnings)push(notes,"Предупреждений штатной миграции: "+preview.warnings+".");
 if(oldDraft&&oldDraft!=current)push(notes,"После подтверждения текущий черновик будет заменён. Его копия останется на роутере.");
 return ask({importJob:true,data:preview.data,running:current,previousDraft:oldDraft},join("\n",notes)+"\n\nЗагрузить в черновик? Рабочие настройки применяются отдельно.");
}
function finishConfigJob(a){
 if(a.exportJob){
  let now=localtime(),name=sprintf("forkop-%04d%02d%02d-%02d%02d.conf",now.year,now.mon,now.mday,now.hour,now.min);
  let raw=fs.readfile(live);
  return backupPanel(raw&&ownerFile(name,raw)?"Полная копия рабочей конфигурации отправлена.":"Не удалось отправить конфигурацию.");
 }
 let current=fs.readfile(live),oldDraft=fs.readfile(draft);
 if(!a.data||a.running!=current||a.previousDraft!=oldDraft||length(a.data)>configUploadLimit)
  return backupPanel("Настройки изменились после предпросмотра. Загрузите файл заново.");
 if(oldDraft&&oldDraft!=current)write((mode=="test"?work:dir)+"before-import-draft",oldDraft);
 if(!fs.stat(work))fs.mkdir(work,0700);
 if(!fs.stat(work+"delta"))fs.mkdir(work+"delta",0700);
 write(draft,a.data);write(base,current);
 return card("Конфигурация в черновике","Проверьте секции и настройки. Для применения потребуется отдельное подтверждение.",[
  [button("Секции","sections"),button("Настройки","settings")],
  [button("Сохранить и применить","apply"),button("Сохранить","save")],[button("‹ Резервная копия","configbackup")],back()]);
}
function dnsEditTarget(c,id){
 if(id=="settings")return {section:c.get_all("forkop","settings"),list:"dns_server",mode:"dns_main_fallback_strategy",
  enabled:"dns_detour_enabled",target:"dns_detour_section",back:"cfg:dns",name:"Основной DNS"};
 let v=c.get_all("forkop",id);
 if(v?.[".type"]=="section"&&v.action=="dns")
  return {section:v,list:"dns_server",mode:"dns_fallback_strategy",enabled:"dns_detour_enabled",target:"dns_detour_section",
   back:"edit:"+id,name:"DNS · "+(v.label||id),owner:id};
 if(v?.[".type"]=="section_interface"){
  let parent=c.get_all("forkop",v.section);
  if(parent?.action=="connection")
   return {section:v,list:"domain_resolver_dns_server",mode:"domain_resolver_dns_fallback_strategy",
    enabled:"domain_resolver_dns_detour_enabled",target:"domain_resolver_dns_detour_section",back:"childcfg:"+id,
    owner:v.section,name:"DNS интерфейса · "+(v.display_name||v.name||id)};
 }
 return null;
}
function dnsSettingsPanel(id,note){
 let c=cursor(),d=dnsEditTarget(c,id);
 if(!d?.section)return sections("Объект DNS больше недоступен.");
 let s=d.section,route=s[d.enabled]=="1",target=route?c.get_all("forkop",s[d.target]||""):null,rows=[],lines=[];
 if(note)push(lines,note,"");
 if(id!="settings")push(rows,[button("DNS-серверы","dnstext:"+id+":servers")]);
 if(id!="settings"){
  push(rows,[button((s[d.mode]=="sequential"?"✓ ":"")+"По очереди","dnsmode:"+id+":sequential"),
   button((s[d.mode]!="sequential"?"✓ ":"")+"Параллельно","dnsmode:"+id+":parallel")]);
 }
 push(lines,"Серверы · "+(join(", ",listOf(s[d.list]))||"по умолчанию"),
  "Опрос · "+(s[d.mode]=="sequential"?"по очереди":"параллельно"),
  "Маршрут · "+(route?(target?.label||s[d.target]||"секция не выбрана"):"напрямую"));
 push(rows,[button((route?"":"✓ ")+"Напрямую","dnsdirect:"+id)]);
 for(let target in slice(filter(secList(c),v=>v.enabled!="0"&&v.action=="connection"&&v[".name"]!=d.owner),0,15)){
  let ref="dnsroute:"+id+":"+target[".name"];
  push(rows,[button((route&&s[d.target]==target[".name"]?"✓ ":"")+"Через "+label(target.label||target[".name"],35),ref)]);
 }
 if(id=="settings")push(rows,[button("Статические записи","dnshosts")]);
 push(rows,[button("‹ Назад",d.back)],back());
 return card(d.name,join("\n",lines),rows);
}
function staticDnsPanel(note){
 let c=cursor(),value=c.get("forkop","settings","static_hosts_text")||"",dnsModule=require("singbox.dns");
 let parsed=dnsModule.static_hosts({static_hosts_text:value}),names=parsed.domains||[],lines=[];
 if(note)push(lines,note,"");
 if(parsed.unsupported)push(lines,"Текущая запись содержит ошибку по правилам Forkop.");
 else push(lines,"Доменных имён · "+length(names));
 for(let name in slice(names,0,8))push(lines,label(name,52)+" · "+join(", ",parsed.predefined[name]));
 if(length(names)>8)push(lines,"Ещё записей · "+(length(names)-8));
 let rows=[[button("Заменить записи","dnstext:settings:hosts")]];
 if(value)push(rows,[button("Очистить записи","dnsclear")]);
 push(rows,[button("‹ Настройки DNS","cfg:dns")],back());
 return card("Статические DNS-записи",join("\n",lines),rows);
}
function saveDnsText(input,text){
 let c=cursor(),d=dnsEditTarget(c,input.id);
 if(!d?.section)return sections();
 if(input.kind=="hosts"){
  if(input.id!="settings"||length(text)>3900)return staticDnsPanel("Пришлите записи длиной до 3900 байт.");
  let normalized=replace(trim(text),/\r/g,""),result=require("singbox.dns").static_hosts({static_hosts_text:normalized});
  if(result.unsupported||!length(result.domains||[]))
   return staticDnsPanel("Проверьте строки. Формат каждой строки — IP-адрес, затем одно или несколько доменных имён.");
  if(!c.set("forkop","settings","static_hosts_text",normalized+"\n")||!c.commit("forkop"))die("static dns");
  return staticDnsPanel("Статические записи изменены в черновике.");
 }
 let servers=split(trim(text),/[[:space:],]+/);
 if(!length(servers)||length(servers)>10||length(text)>700||
    length(filter(servers,v=>!match(v,/^([a-zA-Z0-9._:\/-]+|\[[0-9a-fA-F:]+\](:[0-9]+)?)$/))))
  return dnsSettingsPanel(input.id,"Проверьте адреса DNS-серверов.");
 if(!c.set("forkop",input.id,d.list,servers)||!c.commit("forkop"))die("dns servers");
 return dnsSettingsPanel(input.id,"Изменено в черновике.");
}
function dnsFormAction(op,id,arg){
 if(op=="dnshosts")return staticDnsPanel();
 if(op=="dnsclear")return ask({dnsClear:true},"Удалить статические DNS-записи из черновика?");
 if(op=="dnsform")return dnsSettingsPanel(id);
 let c=cursor(),d=dnsEditTarget(c,id);
 if(!d?.section)return sections();
 if(op=="dnstext"&&index(["servers","hosts"],arg)>=0){
  if(arg=="hosts"&&id!="settings")return dnsSettingsPanel(id);
  editing={dnsText:{id,kind:arg},until:time()+180};
  return card(arg=="hosts"?"Новые статические DNS-записи":"DNS-серверы",
   arg=="hosts"?"Пришлите записи по одной на строку. Например, 192.0.2.10 example.org. Новый список заменит текущий в черновике.":
    "Пришлите адреса DNS-серверов через пробел или по одному на строку.",
   [[button("Отмена",arg=="hosts"?"dnshosts":"dnsform:"+id)]]);
 }
 if(op=="dnsmode"&&index(["parallel","sequential"],arg)>=0){
  if(!c.set("forkop",id,d.mode,arg))die("dns mode");
 }else if(op=="dnsdirect"){
  if(!c.set("forkop",id,d.enabled,"0"))die("dns direct");
  if(d.section[d.target])c.delete("forkop",id,d.target);
 }else if(op=="dnsroute"){
  let target=c.get_all("forkop",arg);
  if(target?.[".type"]!="section"||target.action!="connection"||target.enabled=="0"||arg==d.owner)
   return dnsSettingsPanel(id,"Секция недоступна.");
  if(!c.set("forkop",id,d.target,arg)||!c.set("forkop",id,d.enabled,"1"))die("dns route");
 }else return dnsSettingsPanel(id);
 if(!c.commit("forkop"))die("dns commit");
 return dnsSettingsPanel(id,"Изменено в черновике.");
}
let groupPicker=null,tailPicker=null,dashboardJob=null;
function delayForGroup(groupName){
 try{
  let a=clash.request("GET","/group/"+encode(groupName)+"/delay"+latencyQuery(6000),"");
  let d=parse(a?.body);
  if(a?.status!=200||type(d)!="object")return null;
  dashboardProbe[groupName]={at:time(),delays:d};
  return d;
 }catch(e){return null;}
}
function dashboardJobCard(note){
 let job=dashboardJob;
 if(!job)return panel("Нет текущей проверки.");
 let rows=[],done=job.index>=length(job.routes);
 let lines=[note||(done?"Проверка завершена.":"Проверяются активные секции."),
  "Проверено · "+job.index+" / "+length(job.routes)];
 for(let entry in slice(job.results,-20))push(lines,entry);
 if(!done)push(rows,[button("Обновить прогресс","djob"),button("Остановить","dcancel")]);
 else push(rows,[button("Проверить снова","dall")]);
 push(rows,[button("‹ Дашборд","dashboard")],back());
 return card("Задержка всех секций",join("\n",lines),rows);
}
function startDashboardJob(){
 let p=proxies(),routes=[];
 for(let v in dashboardSections()){
  let name=v.label||v[".name"];
  push(routes,{name,selected:p?.[name]?.now||null,count:length(p?.[name]?.all||[])});
 }
 if(!length(routes))return panel("Активных секций подключения нет.");
 if(dashboardJob&&dashboardJob.index<length(dashboardJob.routes))return dashboardJobCard();
 dashboardJob={routes,index:0,results:[],mid,started:time()};
 let r=dashboardJobCard();
 if(r?.result?.message_id)dashboardJob.mid=r.result.message_id;
 if(!r?.ok)dashboardJob.mid=null;
 return r;
}
function advanceDashboardJob(){
 let job=dashboardJob;
 if(!job||job.index>=length(job.routes))return;
 let r=job.routes[job.index++],d=r.selected?delayForGroup(r.name):null,answers=length(filter(values(d||{}),v=>type(v)=="int"&&v>0));
 push(job.results,label(r.name,42)+" · "+(d?answers+"/"+r.count+" узлов"+(d[r.selected]?" · выбранный "+d[r.selected]+" мс":""):"нет результата"));
 if(job.mid){
  let before=mid;
  mid=job.mid;
  try{dashboardJobCard();}catch(e){}
  mid=before;
 }
}
function dashboardNode(protocolRef,indexText,action,note){
 let pick=nodePicker,idx=int(indexText),tag=pick?.seq==protocolRef&&time()<pick.until?pick.tags[idx]:null;
 if(!tag)return panel("Список узлов устарел. Откройте его заново.");
 let p=proxies(),g=pick.group,source=p?.[g],memberList=source?.all||[];
 if(!source||index(memberList,tag)<0)return panel("Состав группы изменился.");
 let ref=protocolRef+":"+idx,rows=[],lines=[label(node(tag),60),label(g,60)],delay=dashboardDelay(p,g,tag);
 if(note)push(lines,note);
 if(action=="delay"){
  delay=latency(tag);
  let d=dashboardProbe[g]||{at:time(),delays:{}};
  d.delays[tag]=delay;dashboardProbe[g]=d;
  push(lines,delay?"Новый замер · "+delay+" мс":"Узел не ответил в отведённое время.");
 }else push(lines,delay?"Задержка · "+delay+" мс":"Замера пока нет.");
 if(action=="link")return ask({dashLink:{ref,index:idx,seq:protocolRef}},"Показать URI узла в этом личном чате? Ссылка может содержать ключ подключения.");
 if(action=="pin"&&source.type=="Fallback")
  return ask({dashPin:{ref,index:idx,seq:protocolRef,group:g,tag,previous:source.fixed||""}},
   source.fixed==tag?"Снять закрепление узла в Fallback?":"Закрепить "+node(tag)+" в Fallback?");
 push(rows,[button("Измерить задержку","dnodeq:"+ref),button("Получить URI","dlink:"+ref)]);
 if(source.type=="Selector")push(rows,[button("Выбрать узел","pick:"+ref)]);
 if(source.type=="Fallback")push(rows,[button(source.fixed==tag?"Снять закрепление":"Закрепить узел","dpin:"+ref)]);
 push(rows,[button("‹ Узлы",pick.back||"dashboard")],back());
 return card("Узел",join("\n",lines),rows);
}
function finishDashboardAction(a){
 let input=a.dashLink||a.dashPin,pick=nodePicker;
 let tag=pick?.seq==input.seq&&time()<pick.until?pick.tags[input.index]:null;
 let g=pick?.group,p=proxies(),groupNow=p?.[g];
 if(!tag||index(groupNow?.all||[],tag)<0)return panel("Состав группы изменился. Откройте список заново.");
 if(a.dashLink){
  let answer=clash.request("GET","/proxies/"+encode(tag)+"/link","");
  let link=parse(answer?.body)?.url||"";
  if(answer?.status!=200||!match(link,/^(vless|vmess|ss|trojan|socks[45]?|socks4a|https?|http[23]|tuic|hysteria2?|hy2|naive\+https|naive\+quic|mierus?|anytls|tt):\/\/[^[:space:]<>]+$/i)||length(link)>3700)
   return dashboardNode(input.seq,input.index,null,"Ядро не отдаёт URI для этого узла.");
  let rows=[];
  if(length(link)<=256)push(rows,[{text:"Скопировать URI",copy_text:{text:link}}]);
  push(rows,[button("Скрыть URI","dnode:"+input.ref)]);
  return send("<b>URI узла</b>\n\n<code>"+esc(link)+"</code>",rows,true);
 }
 if(groupNow.type!="Fallback"||input.group!=g||input.tag!=tag||(groupNow.fixed||"")!=input.previous)
  return panel("Закрепление изменилось. Откройте группу заново.");
 let wanted=input.previous==tag?"":tag;
 if(mode!="run")return dashboardNode(input.seq,input.index,null);
 let ok=switchTo(g,wanted),updated=ok?proxies()?.[g]:null;
 if(ok&&!api("getMe",{})?.ok){
  switchTo(g,input.previous);
  return panel("Telegram потерял связь после операции. Бот попытался восстановить прежнее закрепление.");
 }
 return dashboardNode(input.seq,input.index,null,!ok?"Ядро не приняло изменение.":
  updated&&(updated.fixed||"")==wanted?(wanted?"Узел закреплён.":"Закрепление снято."):"Ядро приняло запрос, но новое закрепление не подтверждено.");
}
function dashboardGroupMenu(id){
 let c=uci.cursor(),v=c.get_all("forkop",id),p=proxies(),out=[],rows=[];
 if(v?.[".type"]!="section"||v.enabled=="0"||v.action!="connection")return panel("Секция недоступна.");
 let name=v.label||id;
 for(let tag in p?.[name]?.all||[]){
  let t=p[tag]?.type;
  if(index(["URLTest","Fallback"],t)>=0&&index(out,tag)<0)push(out,tag);
 }
 groupPicker={seq:""+seq,until:time()+240,id,tags:out};
 for(let i=0;i<min(length(out),30);i++)
  push(rows,[button(p[out[i]].type+" · "+label(node(out[i]),40),"dgroup:"+seq+":"+i+":0")]);
 push(rows,[button("‹ Дашборд","dashboard")],back());
 return card("Группы · "+name,length(out)?"Выберите группу для просмотра.":"В ядре нет доступных групп URLTest или Fallback в этой секции.",rows);
}
function dashboardGroupDetail(token,indexText,page){
 let pick=groupPicker,idx=int(indexText),tag=pick?.seq==token&&time()<pick.until?pick.tags[idx]:null;
 if(!tag)return panel("Список групп устарел. Откройте его заново.");
 let p=proxies(),g=p?.[tag],rows=[],lines=[];
 if(!g||index(["URLTest","Fallback"],g.type)<0)return dashboardGroupMenu(pick.id);
 let all=g.all||[],offset=max(0,int(page||0)),prefix="dgroup:"+token+":"+idx+":";
 if(offset>=length(all))offset=0;
 let tags=slice(all,offset,offset+7);
 nodePicker={seq:""+seq,until:time()+180,group:tag,tags,back:prefix+offset};
 push(lines,"Выбрано · "+node(g.now),"Узлов · "+length(all));
 if(g.fixed)push(lines,"Закреплено · "+node(g.fixed));
 let c=uci.cursor(),v=c.get_all("forkop",pick.id),name=v?.label||pick.id;
 let kind=g.type=="URLTest"?"urltest":"fallback_group";
 let cfg=filter(items(c,kind),x=>x.section==pick.id&&name+"/"+x.name==tag)[0];
 if(cfg){
  let interval=g.type=="URLTest"?cfg.check_interval:cfg.health_check_interval;
  if(interval)push(lines,"Интервал проверки · "+interval);
  if(g.type=="URLTest"&&cfg.tolerance!=null)push(lines,"Допуск · "+cfg.tolerance+" мс");
  if(g.type=="Fallback"){
   if(cfg.health_check_timeout)push(lines,"Тайм-аут проверки · "+cfg.health_check_timeout);
   if(cfg.attempt_timeout)push(lines,"Тайм-аут подключения · "+cfg.attempt_timeout);
   for(let level in slice(filter(items(c,"fallback_level"),x=>x.group==cfg[".name"]),0,8))
    push(lines,"Уровень "+(level.order||"0")+" · "+label(level.name||level[".name"],35));
  }
 }
 for(let i=0;i<length(tags);i++){
  let t=tags[i],delay=dashboardDelay(p,tag,t);
  push(rows,[button((t==g.now?"✓ ":"")+label(node(t),45)+(delay?" · "+delay+" мс":""),"dnode:"+seq+":"+i)]);
 }
 let nav=[];
 if(offset>0)push(nav,button("‹ Назад",prefix+(offset-7)));
 if(offset+7<length(all))push(nav,button("Далее ›",prefix+(offset+7)));
 if(length(nav))push(rows,nav);
 push(rows,[button("‹ Группы","dglist:"+pick.id)],back());
 return card(g.type+" · "+label(node(tag),55),join("\n",lines),rows);
}
function tailEndpoints(){
 let a=clash.request("GET","/tailscale","");
 return a?.status==200?parse(a.body)?.endpoints:null;
}
function dashTailscale(note,token,indexText,pingIndex){
 let all=tailEndpoints(),rows=[],lines=[];
 if(note)push(lines,note);
 if(!all)return card("Tailscale","Ядро не вернуло состояние.",[[button("‹ Дашборд","dashboard")],back()]);
 if(!length(all))return card("Tailscale","В ядре нет работающих туннелей Tailscale.",[[button("‹ Дашборд","dashboard")],back()]);
 if(token&&tailPicker?.seq==token&&time()<tailPicker.until){
  let tag=tailPicker.tags[int(indexText)],e=filter(all,x=>x.tag==tag)[0];
  if(e){
   push(lines,label(e.name||node(e.tag),40)+" · "+(e.connected?"подключён":e.state||"вне сети"),"Устройств · "+length(e.peers||[]));
   let peers=slice(e.peers||[],0,12);
   if(pingIndex!=null){
    let target=tailPicker.peers?.[int(pingIndex)],peer=filter(e.peers||[],x=>index(x.addresses||[],target)>=0)[0];
    if(peer&&match(target||"",/^[0-9A-Fa-f.:]+$/)){
     let answer=clash.request("GET","/tailscale/"+encode(e.tag)+"/ping?address="+encode(target)+"&timeout=5000","");
     push(lines,"Проверка связи · "+(answer?.status==200?"устройство ответило":"нет ответа"));
    }
   }
   tailPicker={seq:""+seq,until:time()+180,tags:[tag],peers:map(peers,x=>x.addresses?.[0]||"")};
   for(let i=0;i<length(peers);i++)
    if(tailPicker.peers[i])push(rows,[button("Проверить · "+label(peers[i].name||peers[i].hostName||"устройство",38),"dtping:"+seq+":0:"+i)]);
   push(rows,[button("Обновить","dtshow:"+seq+":0")],[button("‹ Tailscale","dtails")],back());
   return card("Tailscale",join("\n",lines),rows);
  }
 }
 tailPicker={seq:""+seq,until:time()+180,tags:map(all,v=>v.tag)};
 for(let i=0;i<min(length(all),20);i++)push(rows,[button(label(all[i].name||node(all[i].tag),45),"dtshow:"+seq+":"+i)]);
 push(rows,[button("‹ Дашборд","dashboard")],back());
 return card("Tailscale","Выберите работающий туннель.",rows);
}
function dashboardExtra(k){
 let p=split(k,":"),op=p[0];
 if(op=="dall")return startDashboardJob();
 if(op=="djob")return dashboardJobCard();
 if(op=="dcancel"){
  dashboardJob=null;
  return panel("Общая проверка остановлена.");
 }
 if(op=="dglist")return dashboardGroupMenu(p[1]);
 if(op=="dgroup")return dashboardGroupDetail(p[1],p[2],p[3]);
 if(op=="dnode"||op=="dnodeq"||op=="dlink"||op=="dpin")
  return dashboardNode(p[1],p[2],{dnodeq:"delay",dlink:"link",dpin:"pin"}[op]);
 if(op=="dtails"||op=="dtshow"||op=="dtping")return dashTailscale(null,p[1],p[2],p[3]);
 return panel();
}
let transferableKinds=["connection_link","subscription_url"];
let cascadeKinds=["wireguard","amneziawg","warp","openvpn-client","openconnect"];
function cascadeIndex(c){
 let sections={},sources={},edges={};
 for(let v in secList(c))if(v.enabled!="0"&&v.action=="connection"){
  let id=v[".name"];sections[id]=v;edges[id]=[];
  if(length(listOf(v.outbound_jsons)))sources[id]=true;
 }
 for(let v in items(c,null)){
  let owner=v.section,kind=v[".type"];
  if(!sections[owner])continue;
  if(index(["connection_link","subscription_url","section_interface","tunnel"],kind)>=0)sources[owner]=true;
  let to=null;
  if(index(transferableKinds,kind)>=0)to=v.detour_section;
  if(kind=="tunnel"){
   if(index(cascadeKinds,v.kind||"wireguard")>=0)to=v.detour_section;
   if(v.kind=="tailscale")to=v.tailscale_detour_section;
  }
  if(to)push(edges[owner],to);
 }
 return {sections,sources,edges};
}
function reachesSection(edges,from,to){
 let todo=[from],seen={};
 while(length(todo)){
  let id=pop(todo);
  if(id==to)return true;
  if(seen[id])continue;
  seen[id]=true;
  for(let target in edges[id]||[])if(!seen[target])push(todo,target);
 }
 return false;
}
function cascadeRouteCard(c,child,note){
 let id=child[".name"],owner=c.get_all("forkop",child.section),map=cascadeIndex(c),rows=[],lines=[];
 if(note)push(lines,note,"");
 let current=child.detour_section?c.get_all("forkop",child.detour_section):null;
 push(lines,"Подключение · "+(current?.label||child.detour_section||"напрямую"),
  "Выбранная секция будет переносить трафик подключения. Для подписки это маршрут самих узлов.");
 push(rows,[button(child.detour_section?"Напрямую":"✓ Напрямую","cascadeset:"+id+":none")]);
 for(let key,v in map.sections){
  if(key==child.section||!map.sources[key]||reachesSection(map.edges,key,child.section))continue;
  let ref="cascadeset:"+id+":"+key;
  push(rows,[button((child.detour_section==key?"✓ ":"")+"Через "+label(v.label||key,42),ref)]);
 }
 if(length(rows)==1)push(lines,"Других включённых секций с подключениями без цикла сейчас нет.");
 let previous=child[".type"]=="subscription_url"?"childcfg:"+id:"route:"+child.section+":uri";
 push(rows,[button("‹ Назад",previous)],back());
 return card("Каскад · "+label((child.tag||child.name||owner?.label||id),44),join("\n",lines),rows);
}
function cascadeAction(op,id,wanted){
 let c=cursor(),child=c.get_all("forkop",id);
 if(index(transferableKinds,child?.[".type"])<0||c.get("forkop",child.section,"action")!="connection")return sections("Подключение больше недоступно.");
 if(op=="cascade")return cascadeRouteCard(c,child);
 if(wanted=="none")c.delete("forkop",id,"detour_section");
 else{
  let map=cascadeIndex(c);
  if(!map.sections[wanted]||!map.sources[wanted]||reachesSection(map.edges,wanted,child.section))
   return cascadeRouteCard(c,child,"Секция недоступна или это подключение образует цикл.");
  if(!c.set("forkop",id,"detour_section",wanted))die("cascade");
 }
 if(!c.commit("forkop"))die("cascade commit");
 let next=cursor();return cascadeRouteCard(next,next.get_all("forkop",id),"Маршрут изменён в черновике.");
}
function protocolChoices(v){
 let native=require("singbox.constants");
 if(v?.[".type"]=="subscription_url")return native.FILTERABLE_PROVIDER_TYPES;
 if(index(["urltest","fallback_level"],v?.[".type"])>=0)return native.FILTERABLE_GROUP_TYPES;
 return null;
}
function exclusionCard(c,v,note){
 let id=v[".name"],modeName=v.server_filter_mode||"all",choices=protocolChoices(v),list=listOf(v.exclude_types),rows=[],lines=[];
 if(note)push(lines,note,"");
 push(lines,"Исключено · "+length(list));
 if(modeName=="all"||modeName=="direct"){
  push(lines,"Чтобы применить список, выберите режим исключения.");
  push(rows,[button("Включить режим исключения","excludemode:"+id)]);
 }else{
  for(let i=0;i<length(choices);i+=2){
   let row=[];
   for(let p in slice(choices,i,i+2))
    push(row,button((index(list,p)>=0?"✓ ":"○ ")+p,"excludetoggle:"+id+":"+p));
   push(rows,row);
  }
  if(length(list))push(rows,[button("Очистить исключения","excludeclear:"+id)]);
 }
 push(rows,[button("‹ Назад",(v[".type"]=="subscription_url"?"childcfg:":"gval:")+id)],back());
 return card("Исключить протоколы",join("\n",lines),rows);
}
function exclusionsAction(op,id,value){
 let c=cursor(),v=c.get_all("forkop",id),choices=protocolChoices(v);
 if(!choices)return sections("Фильтр больше недоступен.");
 let modeName=v.server_filter_mode||"all",list=listOf(v.exclude_types);
 if(op=="excludetypes")return exclusionCard(c,v);
 if(op=="excludemode"){
  if(index(["include","exclude"],modeName)<0&&!c.set("forkop",id,"server_filter_mode","exclude"))die("filter mode");
 }else if(op=="excludeclear")c.delete("forkop",id,"exclude_types");
 else if(op=="excludetoggle"&&index(choices,value)>=0&&index(["include","exclude"],modeName)>=0){
  if(index(list,value)<0)push(list,value);else list=filter(list,x=>x!=value);
  if(length(list)){if(!c.set("forkop",id,"exclude_types",list))die("exclude types");}
  else c.delete("forkop",id,"exclude_types");
 }else return exclusionCard(c,v);
 if(!c.commit("forkop"))die("exclude types commit");
 let next=cursor();return exclusionCard(next,next.get_all("forkop",id),"Изменено в черновике.");
}
let excludedDevicePicker=null;
function configuredExclusions(c){
 return require("core.common").words(c.get("forkop","settings","routing_excluded_ips"));
}
function lanFilterDevices(){
 let names=monitorDeviceNames(),lan=cmd("ifstatus lan"),bridge=lan?.l3_device||lan?.device;
 let add=function(address,hostname){
  let ip=lc(split(address||"","/")[0]),name=trim(hostname||"");
  if(monitorIp.valid_ip(ip)){
   if(name&&name!="*"&&!match(name,/[[:cntrl:]]/))names[ip]=label(name,32);
   else if(names[ip]==null)names[ip]="";
  }
 };
 let leases=cmd("ubus call luci-rpc getDHCPLeases");
 for(let lease in leases?.dhcp_leases||[])add(lease.ipaddr,lease.hostname);
 for(let lease in leases?.dhcp6_leases||[])
  for(let address in [lease.ip6addr,...listOf(lease.ip6addrs)])add(address,lease.hostname);
 uci.cursor().foreach("dhcp","host",host=>{
  for(let address in listOf(host.ip))add(address,host.name);
 });
 for(let line in split(fs.readfile("/proc/net/arp")||"","\n")){
  let p=split(trim(line),/[[:space:]]+/);
  if(bridge&&p[5]==bridge&&p[2]=="0x2")add(p[0]);
 }
 for(let row in [...listOf(lan?.["ipv4-address"]),...listOf(lan?.["ipv6-address"])])
  if(row?.address)delete names[lc(row.address)];
 return names;
}
let conditionDevicePicker=null;
function sectionDeviceEntries(selected,names){
 let all=[],seen={};
 for(let value in ["@system",...selected,...sort(keys(names))]){
  let key=lc(value);
  if(!seen[key]){push(all,value);seen[key]=true;}
 }
 return all;
}
conditionDeviceCard=function(id,f,offset,note){
 let c=cursor(),v=c.get_all("forkop",id);
 if(v?.[".type"]!="section"||!deviceCondition(f))return sections();
 let names=lanFilterDevices(),selected=listOf(v[f]),selectedKeys=map(selected,ip=>lc(ip)),
  all=sectionDeviceEntries(selected,names),first=max(0,int(offset||0));
 if(first>=length(all))first=0;
 let page=slice(all,first,first+8),rows=[],lines=[];
 if(note)push(lines,note,"");
 push(lines,v.label||id,"Выбрано · "+length(selected),
  f=="source_ip_cidr"?"Другие условия секции будут действовать только для выбранных устройств.":
   v.action=="dns"?"Все запросы DNS от выбранных устройств направляются через эту секцию.":
    "Весь трафик выбранных устройств обрабатывается этой секцией.");
 if(f=="source_ip_cidr"&&!hasRuleFilters(v))push(lines,"Сначала задайте условие для трафика или DNS, которое нужно ограничить по устройствам.");
 conditionDevicePicker={id,f,offset:first,seq:""+seq,until:time()+180,page};
 for(let i=0;i<length(page);i++)
  push(rows,[button((index(selectedKeys,lc(page[i]))>=0?"✓ ":"○ ")+label(sourceLabel(lc(page[i]),names),52),"secdevicepick:"+seq+":"+i)]);
 let ref=id+":"+f,nav=[];
 if(first>0)push(nav,button("‹ Назад","secdevices:"+ref+":"+(first-8)));
 if(first+8<length(all))push(nav,button("Далее ›","secdevices:"+ref+":"+(first+8)));
 if(length(nav))push(rows,nav);
 push(rows,[button("Ввести IP или CIDR","secdevicetext:"+ref)],[button("‹ Условия","cond:"+id)]);
 return card(fields[f],join("\n",lines),rows);
};
function sectionDeviceAction(action){
 let p=split(action,":");
 if(p[0]=="secdevices")return conditionDeviceCard(p[1],p[2],p[3]);
 if(p[0]=="secdevicetext"){
  let v=cursor().get_all("forkop",p[1]);
  return v?.[".type"]=="section"&&deviceCondition(p[2])?inputCondition(v,p[2]):sections();
 }
 let picker=conditionDevicePicker;
 if(!picker||picker.seq!=p[1]||time()>=picker.until||!match(p[2]||"",/^[0-7]$/)||!picker.page[int(p[2])])
  return sections("Список устройств устарел. Откройте условие заново.");
 let v=cursor().get_all("forkop",picker.id);
 if(v?.[".type"]!="section")return sections();
 let selected=listOf(v[picker.f]),ip=picker.page[int(p[2])],current=filter(selected,x=>lc(x)!=lc(ip));
 if(length(current)==length(selected))push(current,ip);
 return setField(picker.id,picker.f,current,length(current)==0,picker.offset);
}
function excludedDeviceCard(note,view,offset){
 let c=cursor(),excluded=configuredExclusions(c),names=lanFilterDevices(),rows=[],lines=[];
 if(note)push(lines,note,"");
 if(view!="known")view="excluded";
 let all=view=="known"?sectionDeviceEntries([],names):excluded,first=max(0,int(offset||0));
 if(first>=length(all))first=0;
 let members=slice(all,first,first+8);
 excludedDevicePicker={seq:""+seq,until:time()+180,view,offset:first,members};
 push(lines,"Исключений · "+length(excluded),
  view=="known"?"Выберите устройство. Исключение действует по его IP-адресу.":
   "Forkop пропускает трафик этих адресов и не перехватывает их DNS.");
 for(let i=0;i<length(members);i++){
  let ip=members[i],on=index(excluded,ip)>=0;
  push(rows,[button((on?"✓ ":"＋ ")+label(sourceLabel(ip,names),56),"netexdev:"+seq+":"+i)]);
 }
 if(!length(all))push(lines,view=="known"?"Нет подходящих записей DHCP или ARP. Можно указать IP вручную.":"Исключений нет.");
 let nav=[];
 if(first>0)push(nav,button("‹ Назад","netexclude:"+view+":"+(first-8)));
 if(first+8<length(all))push(nav,button("Далее ›","netexclude:"+view+":"+(first+8)));
 if(length(nav))push(rows,nav);
 push(rows,[button(view=="known"?"К исключениям":"Устройства LAN",view=="known"?"netexclude:excluded:0":"netexclude:known:0"),
  button("Добавить IP или CIDR","netexinput")],
  [button("‹ Настройки сети","cfg:net")],back());
 return card(view=="known"?"Устройства LAN":"Исключения устройств",join("\n",lines),rows);
}
function storeExclusions(c,list){
 if(length(list)){
  if(!c.set("forkop","settings","routing_excluded_ips",list))die("routing exclusions");
 }else if(c.get("forkop","settings","routing_excluded_ips")!=null)c.delete("forkop","settings","routing_excluded_ips");
 if(!c.commit("forkop"))die("routing exclusions commit");
}
function addExclusions(value){
 let c=cursor(),v=split(trim(value),/[[:space:],]+/);
 if(!length(value)||length(value)>1700||length(filter(v,x=>!monitorIp.valid_ip_or_cidr(x))))
  return excludedDeviceCard("Укажите IPv4, IPv6 или подсеть CIDR. Черновик не изменён.");
 let list=configuredExclusions(c);
 for(let ip in v)if(index(list,lc(ip))<0)push(list,lc(ip));
 storeExclusions(c,list);
 return excludedDeviceCard("Адреса добавлены в черновик.");
}
function toggleExcludedDevice(token,indexText){
 let p=excludedDevicePicker,ip=p?.seq==token&&time()<p.until&&match(indexText||"",/^[0-7]$/)?p.members[int(indexText)]:null;
 if(!ip)return excludedDeviceCard("Список устарел. Откройте его заново.",p?.view);
 let c=cursor(),list=configuredExclusions(c),wasExcluded=index(list,ip)>=0;
 if(wasExcluded)list=filter(list,v=>v!=ip);
 else if(p.view=="known"&&(ip=="@system"||monitorIp.valid_ip(ip)))push(list,ip);
 else return excludedDeviceCard("Запись уже удалена из исключений.",p.view,p.offset);
 storeExclusions(c,list);
 return excludedDeviceCard(wasExcluded?"Адрес убран из исключений в черновике.":"Адрес исключён в черновике.",p.view,p.offset);
}

let downloadRouteFields={
 lists:{flag:"download_lists_via_proxy",section:"download_lists_via_proxy_section",title:"Загрузка списков правил"},
 warp:{flag:"warp_profiles_via_proxy",section:"warp_profiles_via_proxy_section",title:"Запрос профилей WARP"}
};
function downloadRoutePanel(kind,note){
 let c=cursor(),opt=downloadRouteFields[kind];
 if(!opt)return settingsCard("updates");
 let s=c.get_all("forkop","settings"),indirect=s[opt.flag]=="1",targetId=s[opt.section],available=cascadeIndex(c);
 let rows=[],lines=[];
 if(note)push(lines,note,"");
 let current=targetId?c.get_all("forkop",targetId):null;
 push(lines,"Текущий маршрут · "+(indirect?(current?.label||targetId||"секция не выбрана"):"напрямую"),
  kind=="lists"?"Маршрут используется для загрузки встроенных списков и удалённых наборов правил.":
   "Маршрут используется для запроса профиля WARP. Маршрут самого туннеля задаётся отдельно.");
 push(rows,[button(indirect?"Напрямую":"✓ Напрямую","dlset:"+kind+":direct")]);
 for(let id,v in available.sections){
  if(!available.sources[id])continue;
  let ref="dlset:"+kind+":"+id;
  push(rows,[button((indirect&&targetId==id?"✓ ":"")+"Через "+label(v.label||id,40),ref)]);
 }
 if(length(rows)==1)push(lines,"Нет другой доступной настройки маршрута. Нужна включённая секция Connection с рабочим источником.");
 push(rows,[button("‹ Обновления","cfg:updates")],back());
 return card(opt.title,join("\n",lines),rows);
}
function setDownloadRoute(kind,id){
 let c=cursor(),opt=downloadRouteFields[kind];
 if(!opt)return settingsCard("updates");
 if(id=="direct"){
  if(!c.set("forkop","settings",opt.flag,"0"))die("direct download");
  if(c.get("forkop","settings",opt.section)!=null)c.delete("forkop","settings",opt.section);
 }else{
  let available=cascadeIndex(c);
  if(!available.sections[id]||!available.sources[id])
   return downloadRoutePanel(kind,"Секция больше недоступна.");
  if(kind=="warp"){
   let core=cmd("forkop get_core_features");
   if(!core?.types?.endpoint?.warp)return downloadRoutePanel(kind,"Установленное ядро не подтвердило поддержку WARP.");
  }
  if(!c.set("forkop","settings",opt.section,id)||!c.set("forkop","settings",opt.flag,"1"))die("download via section");
 }
 if(!c.commit("forkop"))die("download route commit");
 return downloadRoutePanel(kind,"Маршрут изменён в черновике.");
}
function networkSettingsAction(action){
 let p=split(action,":"),op=p[0];
 if(op=="netexclude")return excludedDeviceCard(null,p[1],p[2]);
 if(op=="netexdev")return toggleExcludedDevice(p[1],p[2]);
 if(op=="netexinput"){
  editing={netExclusions:true,until:time()+180};
  return card("Добавить исключение","Пришлите IPv4, IPv6 или CIDR. Несколько адресов можно указать через пробел или по одному на строку.",[
   [button("Отмена","netexclude")],back()]);
 }
 if(op=="dlroute")return downloadRoutePanel(p[1]);
 if(op=="dlset")return setDownloadRoute(p[1],p[2]);
 if(op=="dlreseturl"){
  let c=cursor();
  if(c.get("forkop","settings","latency_test_url")!=null)c.delete("forkop","settings","latency_test_url");
  if(!c.commit("forkop"))die("latency url reset");
  return settingsCard("updates","В черновике восстановлен адрес проверки по умолчанию.");
 }
 return settingsCard();
}
function handle(u){
 if(!allowed(u))return;
 seq=u.update_id;
 let q=u.callback_query,text=u.message?.text||"";
 if(!q){monitorFollow=null;componentFollow=null;dashboardFollow=null;}
 if(q){
  if(mode!="test")api("answerCallbackQuery",{callback_query_id:q.id});
  editing=null;
  awaiting=null;
  let data=q.data||"";
  let action=decodeCallback(data);
  if(!action){
   pending=null;
   monitorFollow=null;
   componentFollow=null;
   dashboardFollow=null;
   return home();
  }
  if(monitorFollow&&(!match(action,/^(connections|closed|connsort|connfollow)(:|$)/)||monitorFollow.mid!=mid))monitorFollow=null;
  if(dashboardFollow&&(dashboardFollow.mid!=mid||!match(action,/^(dashboard$|dash:|dfollow:)/)))dashboardFollow=null;
  if(componentFollow&&(componentFollow.mid!=mid||
     index(["compout:"+componentFollow.id,"compfollow:"+componentFollow.id],action)<0))componentFollow=null;
  if(closeJob&&closeJob.mid==mid&&action!="connjob")closeJob.mid=null;
  if(dashboardJob&&dashboardJob.mid==mid&&index(["djob","dcancel","dall"],action)<0)dashboardJob.mid=null;
  if(logFollow&&logFollow.mid==mid&&!match(action,/^(journal:|logstop:|logfollow:|logexport:)/))logFollow=null;
  if(validConfirm(action,time())){
   let confirmed=pending.action;
   let expectedMid=pending.message;
   pending=null;
   if(confirmed?.supportAction=="disconnectMatching"&&(!mid||mid!=expectedMid))
    return connectionPanel(0,false,"Откройте подтверждение заново из списка соединений.");
   if(index(["installerStop","installerRemove"],confirmed?.supportAction)>=0&&(!mid||mid!=expectedMid))
    return componentJobCard("Откройте подтверждение заново из раздела «Компоненты».");
   if(confirmed?.reboot){
    if(!mid||mid!=expectedMid)
     return card("Перезагрузка","Откройте подтверждение заново из раздела «Статус».",[[button("Статус","status")],back()]);
    return rebootRouter();
   }
   if(confirmed?.importJob||confirmed?.exportJob)return finishConfigJob(confirmed);
   if(confirmed?.dashLink||confirmed?.dashPin)return finishDashboardAction(confirmed);
   if(confirmed?.dnsClear){
    let c=cursor();c.delete("forkop","settings","static_hosts_text");
    if(!c.commit("forkop"))die("clear static dns");
    return staticDnsPanel("Статические записи удалены из черновика.");
   }
   if(confirmed?.ovpnJob)return commitOvpn(confirmed);
   if(confirmed?.nativeTunnelJob)return nativeTunnelAction(confirmed.nativeTunnelJob,confirmed.id,null,true);
   if(confirmed?.formJob){let p=split(confirmed.formJob,":");return advancedForms(p[0],p[1],p[2],p[3],true);}
   if(confirmed?.supportAction)return performSupport(confirmed);
   if(confirmed?.sectionJob)return advancedSection(confirmed.sectionJob,true);
   if(confirmed?.vpnAction)return performVpn(confirmed);
   if(confirmed?.service=="restart"){
    let rc=system("/etc/init.d/forkop restart >/dev/null 2>&1");
    return card("Статус",rc==0&&cmd("forkop get_status")?.running?"Forkop перезапущен.":"Запуск проверьте в статусе.",[[button("Статус","status")],back()]);
   }
   return type(confirmed)=="object"?perform(confirmed):sectionAction(confirmed,true);
  }
  pending=null;
  if(action=="subs")return subscriptions();
  if(action=="subadd")return subscriptionTargetPage();
  if(action=="subsync")return view("subupdate");
  if(match(action,/^subkey:[A-Za-z0-9_]+$/))return inputLink(split(action,":")[1]);
  if(match(action,/^(subpage|subpick):[0-9]+:[0-9]+$/)){
   let p=split(action,":");
   return p[0]=="subpage"?subscriptionTargetPage(p[1],p[2]):pickSubscriptionTarget(p[1],p[2]);
  }
  if(match(action,/^(cascade|cascadeset|excludetypes|excludemode|excludeclear|excludetoggle):/)){
   let p=split(action,":");
   return p[0]=="cascade"||p[0]=="cascadeset"?cascadeAction(p[0],p[1],p[2]):exclusionsAction(p[0],p[1],p[2]);
  }
  if(match(action,/^(connfacet|connfacpick|connmatching|connjob|connsort|connfollow)(:|$)/))return monitorActions(action);
  if(match(action,/^(dall|djob|dcancel|dglist|dgroup|dnode|dnodeq|dlink|dpin|dtails|dtshow|dtping)(:|$)/))return dashboardExtra(action);
  if(match(action,/^(netexclude|netexinput|netexdev|dlroute|dlset|dlreseturl)(:|$)/))return networkSettingsAction(action);
  if(action=="cfgkeyclear")return setConfig("yacd_secret_key",null,"clear");
  if(action=="cfgkeygen")return setConfig("yacd_secret_key",null,"generate");
  if(match(action,/^vpnauto:/))return extraView(action);
  if(match(action,/^(secdevices|secdevicepick|secdevicetext):/))return sectionDeviceAction(action);
  if(match(action,/^(compout|compfollow|compstop|compinput|comptext|componentremove)(:|$)/)){
   let p=split(action,":");return componentAction(p[0],p[1],p[2]);
  }
  if(match(action,/^(clcfg|clflow|clgen):/)){
   let p=split(action,":");
   if(p[0]=="clflow")return saveClientEdit({id:p[1],clientId:p[2],key:"flow"},null,p[3]);
   if(p[0]=="clgen")return saveClientEdit({id:p[1],clientId:p[2],key:p[3]},null,"generate");
   return clientEdit(p[1],p[2],p[3]);
  }
  if(match(action,/^diagroute:[0-9]+(:retry)?$/)){
   let p=split(action,":");
   if(!diagnosticsSnapshot||time()-diagnosticsSnapshot.at>180)diagnosticsSnapshot=diagnosticCapture();
   return checkRoutePage(diagnosticsSnapshot,p[1],p[2]=="retry");
  }
  if(match(action,/^vpntd:/)){let p=split(action,":");return tailscaleServerDetour(p[1],p[2]);}
  if(match(action,/^rulesmode:/)){let p=split(action,":");return changeRuleMode(p[1],p[2]);}
  if(match(action,/^logcopyfile:/)){let p=split(action,":");return downloadLogSnapshot(p[1],p[2]);}
  if(match(action,/^logcopy:/)){let p=split(action,":");return copyJournal(p[1],p[2],p[3]);}
  if(match(action,/^dfollow:[0-9]+$/))return toggleDashboardFollow(split(action,":")[1]);
  if(match(action,/^(vpnp|vpnps|clientqr|clientqwg):/)){
   let p=split(action,":");
   if(p[0]=="clientqr")return clientQr(p[1],p[2],p[3]);
   if(p[0]=="clientqwg")return issuedProfile(p[1],p[2],true);
   if(p[0]=="vpnps")return setVpnParam(p[1],p[2],p[3]);
   return p[2]?vpnParamPrompt(p[1],p[2]):vpnParamCard(p[1]);
  }
  if(action=="configbackup")return backupPanel();
  if(action=="configexport")
   return ask({exportJob:true},"Отправить действующую конфигурацию в этот чат? Файл содержит ключи, пароли и ссылки подписок, если они настроены.");
  if(action=="configupload"){
   editing={configImport:true,until:time()+180};
   return card("Импорт Forkop","Пришлите файл forkop, .conf или .uci до 1 МиБ. Бот попробует удалить сообщение с файлом и покажет предпросмотр без секретных значений.",[[button("Отмена","configbackup")],back()]);
  }
  if(match(action,/^(dnsform|dnshosts|dnsclear|dnstext|dnsmode|dnsroute|dnsdirect)(:|$)/)){
   let p=split(action,":");return dnsFormAction(p[0],p[1],p[2]);
  }
  if(action=="rebootAsk"||action=="router")return routerPanel(true);
  if(match(action,/^(tovpn|tadvanced|tadvfield|tadvpick|tadvclear):/)){
   let p=split(action,":"),t=nativeTunnel(cursor(),p[1]);
   if(p[0]=="tovpn"){
    if(t?.kind!="openvpn-client")return sections();
    editing={ovpnId:p[1],until:time()+180};
    return card("Импорт OpenVPN","Пришлите .ovpn как файл до 128 КиБ или вставьте его текст. Бот попробует удалить сообщение с профилем и предложит подтверждение.",[[button("Отмена","ntedit:"+p[1])]]);
   }
   if(p[0]=="tadvanced")return advancedTunnelCard(p[1],p[2]);
   if(p[0]=="tadvfield")return openAdvancedField(p[1],p[2]);
   return setAdvancedTunnel({id:p[1],key:p[2]},null,p[3],p[0]=="tadvclear");
  }
  if(match(action,/^(monitor|connections|closed|connshow|connsearch|connreset|connclose|conncloseall|logs|journal|logsearch|logreset|logexport|lograw|logfollow|logstop|diagfile|diagdetail|diagnostics|service|componentjob|componentlog|componentvariants|componentinstall)(:|$)/)){let p=split(action,":");return supportOperations(p[0],p[1],p[2]);}
  if(match(action,/^(ntlist|ntnew|ntadd|ntedit|ntfield|ntflag|ntdetour|ntdel|ntwarp|npedit|npfield|npadd|npdel):/)){let p=split(action,":");return nativeTunnelAction(p[0],p[1],p[2],false);}
  if(match(action,/^(childcfg|childfield|childtoggle|childmode|childdetour|vpnjson|jsonlist|jsoninput|wgimport|jsonremove):/)){let p=split(action,":");return advancedForms(p[0],p[1],p[2],p[3],false);}
  if(match(action,/^(vpn|vpnedit|vpntoggle|vpnname|vpnport|vpnnew|vpncreate|vpntext|vpndel|vpnwan|vpnclients|clientnew|client|clientroute|clientmode|clientshow|clientdel|vpnsecurity|vpntransport|vpnrouting|vpnsec|vpntrans|vpnxhttp|vpnroute|vpnrsec|vpnkeys|tunnel|tailcfg|vpnspecial|vpnswitch|ovpnnet|clientprofile|awggen|settings|cfg|config|cfgset|status|diagnostics|dns|routes|restart|monitor|connections|logs|journal|components)(:|$)/))return extraView(action);
  if(match(action,/^(group|rulesets|rulesadd|rulesdel|gadd|gval|gf|gm|gtoggle|gdel):/))return advancedSection(action,false);
  if(match(action,/^(dashboard|dash|page|pick|probe|exit|subupdate|rulesupdate|sections|allsec|cond|builtin|field|clearfield|flip|route|routeadd|routeact|routedel|add|save|reset|apply|edit|delete|list|toggle|move|act|up|down|review)(:|$)/))return view(action);
  return home();
 }
 pending=null;
 let fieldInput=editing;
 editing=null;
 let isBotCommand=match(text,/^\/(start|vpn|settings|status|monitor|logs|components|dashboard|sections)(@[a-zA-Z0-9_]+)?$/);
 if(awaiting&&!isBotCommand)return acceptLink(u.message);
 awaiting=null;
 if(fieldInput?.configKey&&index(["core_path","yacd_key"],configFields[fieldInput.configKey]?.kind)>=0&&
    time()<=fieldInput.until&&text&&!isBotCommand)
  return setConfig(fieldInput.configKey,trim(text),null,u.message.message_id);
 if(fieldInput?.vpnParam&&time()<=fieldInput.until&&text&&
    !isBotCommand)
  return setVpnParam(fieldInput.vpnParam.id,fieldInput.vpnParam.key,null,u.message);
 if(fieldInput?.routeField=="sub"&&time()<=fieldInput.until&&
    (match(text,/^\/[^\/]+\/.+$/)||localSubscriptionPath(text)))
  return saveRoute(fieldInput,u.message);
 if(fieldInput?.installerInput&&time()<=fieldInput.until&&text&&!isBotCommand)
  return submitInstallerText(fieldInput.installerInput,text);
 if(fieldInput?.ruleInput&&time()<=fieldInput.until&&text&&!isBotCommand)
  return addRuleReference(fieldInput.ruleInput,u.message);
 if(fieldInput?.clientEdit&&time()<=fieldInput.until&&text&&!isBotCommand)
  return saveClientEdit(fieldInput.clientEdit,u.message);
 if(fieldInput?.configImport&&time()<=fieldInput.until){
  if(u.message?.document)return importConfigMessage(u.message);
  if(!match(text,/^\//))return backupPanel("Для импорта отправьте файл как документ.");
 }
 if(fieldInput?.ovpnId&&time()<=fieldInput.until&&(u.message?.document||(text&&substr(text,0,1)!="/")))
  return importOvpn(fieldInput.ovpnId,u.message);
 if(fieldInput&&time()<=fieldInput.until&&text&&substr(text,0,1)!="/"){
  if(fieldInput.netExclusions)return addExclusions(trim(text));
  if(fieldInput.dnsText)return saveDnsText(fieldInput.dnsText,trim(text));
  if(fieldInput.configKey)return setConfig(fieldInput.configKey,trim(text));
  if(fieldInput.opsInput){
   let value=label(trim(text),75);
   if(fieldInput.opsInput=="logs"){journalTerm=value;return opsJournal(fieldInput.level);}
   monitorTerm=value;return connectionPanel(0,fieldInput.closed);
  }
  if(fieldInput.advancedTunnelInput)return setAdvancedTunnel(fieldInput.advancedTunnelInput,u.message);
  if(fieldInput.nativeTunnelInput)return setNativeTunnelField(fieldInput.nativeTunnelInput,u.message);
  if(fieldInput.routeExtra)return setRouteExtra(fieldInput.routeExtra,u.message);
  if(fieldInput.jsonInput)return saveJson(fieldInput.jsonInput,u.message);
  if(fieldInput.groupInput)return setGroupField(fieldInput.groupInput,trim(text));
  if(fieldInput.specialId)return setSpecial(fieldInput.specialId,fieldInput.specialKey,trim(text),u.message.message_id);
  if(fieldInput.clientServer)return newClient(fieldInput.clientServer,trim(text));
  if(fieldInput.vpnId)return setVpn(fieldInput.vpnId,fieldInput.vpnKey,trim(text));
  return fieldInput.routeField?saveRoute(fieldInput,u.message):setField(fieldInput.id,fieldInput.f,trim(text),false);
 }
 let matchCommand=match(text,/^\/(vpn|settings|status|monitor|logs|components|dashboard|sections)(@([a-zA-Z0-9_]+))?$/);
 if(matchCommand&&(!matchCommand[3]||lc(matchCommand[3])==lc(botUsername))){
  let op=matchCommand[1];
  if(op=="dashboard"||op=="sections")return view(op);
  return op=="logs"||op=="monitor"?supportOperations(op):extraView(op);
 }
 return home();
}
function monitor(){
 if(!fs.stat(dir+"alerts") || time()-started<90)return;
 let s=cmd("forkop get_status"),w=cmd("ifstatus wan"),d=cmd("forkop check_dns");
 let problem=!w?.up?"WAN недоступен":!s?.running?"Forkop остановлен":!d?.local?.answered?"Нет ответа локального DNS":"";
 failures=problem?failures+1:0;
 if(problem!=alertState && (!problem||failures>=2)){
  if(send(problem||"WAN, Forkop и DNS снова работают.")?.ok)alertState=problem;
 }
}
if(!match(owner,/^[1-9][0-9]{4,15}$/))exit(1);
if(mode=="test"){
 let startupAttempts=0,startupWaits=0;
 let fakeStartup=(method,body)=>{
  if(method=="getMe"){
   startupAttempts++;
   return startupAttempts<=8?null:{ok:true,result:{username:"fixture_test_bot",is_bot:true}};
  }
  return startupAttempts<=8?null:{ok:true,result:{url:""}};
 };
 if(!awaitTelegram(true,fakeStartup,()=>startupWaits++)||startupAttempts!=9||startupWaits!=8)
  die("Telegram startup recovery");
 startupAttempts=0;
 if(awaitTelegram(false,fakeStartup,()=>{})||startupAttempts!=5)die("Telegram bounded verification");
 if(awaitTelegram(true,()=>({ok:false,error_code:401}),()=>die("invalid token retried")))die("Telegram terminal auth");
 print("TELEGRAM STARTUP RECOVERY OK\n");
 if(!validTelegramDocumentId("Fixture_A-1")||validTelegramDocumentId("")||validTelegramDocumentId("Fixture/A"))
  die("Telegram document ID");
 let u={message:{from:{id:int(owner)},chat:{id:int(owner),type:"private"}}};
 if(!allowed(u)||allowed({})||allowed({message:{chat:u.message.chat,from:{id:0}}}))exit(4);
 u.message.chat.type="group"; if(allowed(u))exit(5);
 pending={code:"yes1",until:10};if(validConfirm("yes2",5)||validConfirm("yes1",11)||!validConfirm("yes1",10))exit(6);
 for(let row in menu())for(let b in row)if(length(b.callback_data)>64)exit(7);
 print("ACL + callbacks OK\n",status(),"\n",nodes(),"\n",traffic(),"\n",dns(),"\n",routes(),"\n");
 work="/tmp/tg-draft-test/";draft=work+"forkop";base=work+"base";saved=work+"saved";reset();
 let longId="audit_section_with_a_long_identifier_for_callback_regression_test_123456789";
 let longAction="toggle:"+longId,longButton=button("Test long callback",longAction);
 if(length(longButton.callback_data)>64||decodeCallback(longButton.callback_data)!=longAction||
    decodeCallback(callbackPrefix+"@unknown")!=null||decodeCallback("wrong")!=null)die("callback reference");
 let longCursor=cursor();
 if(!longCursor.set("forkop",longId,"section")||!longCursor.set("forkop",longId,"enabled","0")||
    !longCursor.set("forkop",longId,"action","block")||!longCursor.set("forkop",longId,"destinations","example.org")||
    !longCursor.commit("forkop"))die("long section fixture");
 handle({update_id:42,callback_query:{id:"fixture",data:longButton.callback_data,
  from:{id:int(owner)},message:{message_id:123,chat:{id:int(owner),type:"private"},from:{is_bot:true}}}});
 if(cursor().get("forkop",longId,"enabled")!="1")die("callback dispatch");
 reset();
 print("LONG CALLBACK DISPATCH OK\n");
 initDraft();
 let realLive=live,fixtureLive=work+"fixture-live",originalDraft=fs.readfile(draft);
 live=fixtureLive;
 let cleanUpdate=originalDraft+"\n# external update\n";
 write(live,cleanUpdate);initDraft();
 if(fs.readfile(draft)!=cleanUpdate||fs.readfile(base)!=cleanUpdate||draftNotice())die("clean draft rebase");
 let dirtyDraft=cleanUpdate+"# bot edit\n";
 write(draft,dirtyDraft);write(live,cleanUpdate+"# other edit\n");initDraft();
 if(fs.readfile(draft)!=dirtyDraft||fs.readfile(base)!=cleanUpdate||
    index(draftNotice()||"","заблокировано")<0)die("dirty draft conflict");
 live=realLive;fs.unlink(fixtureLive);reset();
 print("LUCI DRAFT SYNC OK\n");
 if(esc("<a&b>")!="&lt;a&amp;b&gt;")die("escaping");
 let main=menu();
 if(length(main)!=5||length(main[0])!=2||main[0][0].callback_data!=callbackPrefix+"sections"||
    length(main[4])!=1||main[4][0].callback_data!=callbackPrefix+"router"||main[4][0].style!="danger")die("main menu");
 home();view("sections");
 for(let key in ["vpn","settings","cfg:dns","cfg:net","cfg:traffic","cfg:service","cfg:updates","status","monitor","logs","journal:error","components"])
  extraView(key);
 connectionPanel(0,false);connectionPanel(0,true);opsJournal("warn");componentJobCard();
 supportOperations("componentvariants");supportOperations("componentinstall","base");
 if(pending?.action?.supportAction!="installer")die("installer consent");
 pending=null;supportOperations("service","reload");
 if(pending?.action?.command!="reload")die("service consent");
 pending=null;print("SUPPORT OPERATIONS OK\n");
 let original=fs.readfile(live),originalSection=secList(cursor())[0][".name"];
 let identical=prepareConfigImport(original);
 if(identical.error||length(identical.lines))die("unchanged import");
 let fixture=cursor();
 if(!fixture.set("forkop",originalSection,"label","Renamed fixture")||!fixture.commit("forkop"))die("renamed fixture");
 let preview=prepareConfigImport(fs.readfile(draft));
 if(preview.error||!length(preview.lines)||original!=fs.readfile(live))die("import preview");
 reset();
 finishConfigJob({importJob:true,data:preview.data,running:original,previousDraft:null});
 if(cursor().get("forkop",originalSection,"label")!="Renamed fixture"||fs.readfile(live)!=original)die("import stage");
 let renamed=activeRoutes({"Renamed fixture":{now:"Auto link"},"Auto link":{now:"Server A"}},secList(cursor()));
 if(renamed[0]?.name!="Renamed fixture"||renamed[0]?.nested!="Server A")die("dynamic status");
 dnsFormAction("dnsroute","settings",originalSection);
 if(cursor().get("forkop","settings","dns_detour_section")!=originalSection)die("main DNS route");
 dnsFormAction("dnsdirect","settings");
 saveDnsText({id:"settings",kind:"hosts"},"192.0.2.10 example.org");
 if(!cursor().get("forkop","settings","static_hosts_text"))die("static DNS");
 let wrong=prepareConfigImport("config settings 'settings'\n option config_version '999.0.0'\n");
 if(!wrong.error)die("unsupported import version");
 let legacy=prepareConfigImport("config settings 'settings'\n option config_version '1.0.5'\nconfig section 'legacy'\n option label 'Legacy fixture'\n option action 'bypass'\n");
 if(legacy.error||legacy.from!="1.0.5"||legacy.to!="2.0.0"||!length(legacy.lines))die("legacy import");
 reset();
 print("CONFIG BACKUP + DNS + DYNAMIC STATUS OK\n");
 let settingsChat={type:"private",id:int(owner)},settingsActor={id:int(owner)},settingsUpdate=950;
 let pressSetting=function(action){
  handle({update_id:++settingsUpdate,callback_query:{id:"fixture",data:callbackPrefix+action,from:settingsActor,
   message:{message_id:123,chat:settingsChat,from:{is_bot:true}}}});
 };
 let typeSetting=function(text){
  handle({update_id:++settingsUpdate,message:{text,chat:settingsChat,from:settingsActor}});
 };
 let previousExclusions=configuredExclusions(cursor());
 pressSetting("cfg:net");pressSetting("netexclude");pressSetting("netexinput");
 typeSetting("192.0.2.10 2001:db8::/64");
 let newExclusions=configuredExclusions(cursor());
 if(index(newExclusions,"192.0.2.10")<0||index(newExclusions,"2001:db8::/64")<0)die("network exclusions");
 excludedDevicePicker={seq:"fixture",until:time()+30,view:"excluded",offset:0,members:["192.0.2.10"]};
 pressSetting("netexdev:fixture:0");
 if(index(configuredExclusions(cursor()),"192.0.2.10")>=0)die("remove exclusion");
 pressSetting("netexinput");typeSetting("not-an-address");
 if(index(configuredExclusions(cursor()),"not-an-address")>=0)die("invalid exclusion");
 pressSetting("cfg:updates");pressSetting("dlroute:lists");pressSetting("dlset:lists:"+originalSection);
 let settings=cursor().get_all("forkop","settings");
 if(settings.download_lists_via_proxy!="1"||settings.download_lists_via_proxy_section!=originalSection)die("list route");
 if(cmd("forkop get_core_features")?.types?.endpoint?.warp){
  pressSetting("dlroute:warp");pressSetting("dlset:warp:"+originalSection);
  if(cursor().get("forkop","settings","warp_profiles_via_proxy_section")!=originalSection)die("warp route");
 }
 pressSetting("dlset:warp:direct");
 settings=cursor().get_all("forkop","settings");
 if(settings.warp_profiles_via_proxy!="0"||settings.warp_profiles_via_proxy_section!=null)die("direct warp route");
 pressSetting("config:latency_test_url");typeSetting("https://probe.example.org/generate_204");
 if(cursor().get("forkop","settings","latency_test_url")!="https://probe.example.org/generate_204")die("latency URL");
 pressSetting("dlreseturl");
 if(cursor().get("forkop","settings","latency_test_url")!=null)die("latency URL reset");
 pressSetting("config:enable_badwan_interface_monitoring");pressSetting("cfgset:enable_badwan_interface_monitoring:1");
 if(cursor().get("forkop","settings","enable_badwan_interface_monitoring")!="0")die("WAN monitoring");
 pressSetting("save");
 if(fs.readfile(saved)!=fs.readfile(draft)||fs.readfile(saved+".base")!=original)die("network settings save");
 pressSetting("reset");
 if(fs.readfile(draft)!=original||fs.readfile(base)!=original||fs.stat(saved)||fs.stat(saved+".base"))die("network settings reset");
 if(join(" ",configuredExclusions(cursor()))!=join(" ",previousExclusions)||fs.readfile(live)!=original)die("network settings isolation");
 print("SETTINGS NETWORK + DOWNLOAD ROUTES + LATENCY OK\n");
 pressSetting("config:bootstrap_dns_server");
 typeSetting("1.1.1.1\ntls://9.9.9.9 1.1.1.1");
 let bootstrap=cursor().get("forkop","settings","bootstrap_dns_server");
 if(join(",",bootstrap)!="1.1.1.1,tls://9.9.9.9")die("Bootstrap DNS list");
 pressSetting("config:bootstrap_dns_server");typeSetting("https://dns.example.org/dns-query");
 if(join(",",cursor().get("forkop","settings","bootstrap_dns_server"))!=join(",",bootstrap))
  die("Bootstrap DNS accepted hostname");
 pressSetting("config:config_path");typeSetting("/tmp/telegram-forkop/core/config.json");
 pressSetting("config:cache_path");typeSetting("/tmp/telegram-forkop/core/cache.db");
 if(cursor().get("forkop","settings","config_path")!="/tmp/telegram-forkop/core/config.json"||
    cursor().get("forkop","settings","cache_path")!="/tmp/telegram-forkop/core/cache.db")die("custom core paths");
 pressSetting("config:cache_path");typeSetting("/tmp/../cache.db");
 if(cursor().get("forkop","settings","cache_path")!="/tmp/telegram-forkop/core/cache.db")die("unsafe core path");
 pressSetting("cfgset:enable_yacd_wan_access:1");pressSetting("cfgset:enable_yacd:1");pressSetting("cfgkeyclear");
 pressSetting("cfgset:enable_yacd_wan_access:0");
 if(cursor().get("forkop","settings","enable_yacd_wan_access")=="1")die("WAN without YACD");
 pressSetting("cfgset:enable_yacd:0");
 pressSetting("cfgset:enable_yacd_wan_access:0");
 if(!cursor().get("forkop","settings","yacd_secret_key")&&
    cursor().get("forkop","settings","enable_yacd_wan_access")=="1")die("WAN without key");
 pressSetting("config:yacd_secret_key");typeSetting("fixture-yacd-key-private");
 pressSetting("cfgset:enable_yacd_wan_access:0");pressSetting("cfgkeyclear");
 let yacd=cursor().get_all("forkop","settings");
 if(yacd.enable_yacd_wan_access!="1"||yacd.yacd_secret_key!="fixture-yacd-key-private")
  die("YACD key protection");
 pressSetting("cfgset:enable_yacd_wan_access:1");pressSetting("cfgkeyclear");
 if(cursor().get("forkop","settings","yacd_secret_key")!=null)die("YACD key clear");
 pressSetting("add");let deviceSection="section_tg"+seq;
 let refs=function(field){return deviceSection+":"+field;};
 pressSetting("field:"+refs("destinations"));typeSetting("example.org");
 pressSetting("field:"+refs("source_ip_cidr"));
 if(conditionDevicePicker?.page[0]!="@system")die("system device option");
 pressSetting("secdevicepick:"+conditionDevicePicker.seq+":0");
 if(index(listOf(cursor().get("forkop",deviceSection,"source_ip_cidr")),"@system")<0)die("system selected");
 pressSetting("secdevicetext:"+refs("source_ip_cidr"));typeSetting("@system 192.0.2.10 2001:db8::/64");
 pressSetting("field:"+refs("fully_routed_ips"));
 if(conditionDevicePicker?.page[0]!="@system")die("fully routed picker");
 pressSetting("secdevicepick:"+conditionDevicePicker.seq+":0");
 let deviceDraft=cursor().get_all("forkop",deviceSection);
 if(join(",",deviceDraft.source_ip_cidr)!="192.0.2.10,2001:db8::/64"||
    index(listOf(deviceDraft.fully_routed_ips),"@system")<0)die("move same device between fields");
 pressSetting("secdevicepick:"+conditionDevicePicker.seq+":0");
 if(cursor().get("forkop",deviceSection,"fully_routed_ips")!=null)die("remove picked device");
 pressSetting("reset");
 if(fs.readfile(draft)!=original||fs.readfile(live)!=original)die("section and settings isolation");
 print("SECTION DEVICES + BOOTSTRAP DNS + CORE PATHS + YACD OK\n");
 let journalFixture=["user.info forkop: starting","daemon.warn sing-box: DNS timeout","daemon.err sing-box: ERROR timeout"];
 if(length(selectLogLines(journalFixture,"error","TIMEOUT"))!=1||
    length(selectLogLines(journalFixture,"warn",""))!=1||
    length(selectLogLines(journalFixture,"all",""))!=3)die("journal filters");
 if(index(maskJournalLine("token=secret-demo-value"),"secret-demo-value")>=0)die("journal credential masking");
 supportOperations("journal","all","0");supportOperations("lograw");
 if(pending?.action?.supportAction!="rawlog")die("raw log confirmation");
 pending=null;
 supportOperations("diagnostics");
 for(let key in keys(diagnosticSections))supportOperations("diagdetail",key);
 if(!diagnosticsSnapshot?.service||!diagnosticsSnapshot?.dns)die("diagnostic snapshots");
 print("FULL JOURNAL + DIAGNOSTICS OK\n");
 let unicodeLog="<маршрут> 🔎 ";
 for(let i=0;i<10;i++)unicodeLog+="абвгдежзийклмнопрстуфхцчшщъыьэюя";
 let copyParts=telegramTextParts(unicodeLog,256);
 if(length(copyParts)<2||join("",copyParts)!=unicodeLog||length(telegramTextParts(copyParts[0],256))!=1)
  die("Unicode clipboard length");
 logCopySnapshot={ref:"fixture",until:time()+30,level:"warn",pages:copyParts};
 pressSetting("logcopy:warn:fixture:1");
 if(logCopySnapshot.page||logCopySnapshot.ref!="fixture")die("clipboard page snapshot");
 logCopySnapshot=null;
 let terminal=installerPlainText(chr(27)+"[1;31mУстановщик"+chr(27)+"[0m\r\n"+
  chr(27)+"]0;old caption"+chr(7)+"password=fixture-installer-secret");
 if(terminal!="Установщик\npassword=[скрыто]")die("installer output sanitation");
 if(!sameInstaller({id:"1700000000-1"},"1700000000-1")||
    sameInstaller({id:"1700000000-2"},"1700000000-1")||
    sameInstaller({id:"1700000000-1"},"1700000000-1;echo"))die("installer run binding");
 if(installerStartCommand({supportAction:"installerRemove",purge:false})!="forkop installer_start uninstall '' 0 ru"||
    installerStartCommand({supportAction:"installerRemove",purge:true})!="forkop installer_start uninstall '' 1 ru")
  die("installer removal options");
 if(!installerStatus()?.running){
  mid=123;
  pressSetting("componentremove");pressSetting("componentremove:keep");
  if(pending?.action?.supportAction!="installerRemove"||pending.action.purge||pending.message!=123)die("uninstall keep confirmation");
  let removeCode=pending.code;
  mid=124;pressSetting(removeCode);
  if(pending)die("uninstall confirm from another message");
  mid=123;pressSetting("componentremove:purge");
  if(!pending?.action?.purge)die("uninstall purge confirmation");
  pressSetting("components");
  if(pending)die("uninstall cancellation");
  mid=null;
 }
 pressSetting("compstop:1700000000-1");
 if(pending)die("stop for stale run");
 let originalInstallerStatus=installerStatus,installerOutputPath=nativeInstaller.paths.output;
 let fixtureRun={id:"1700000000-1",running:true,interactive:true,action:"update"};
 installerStatus=()=>fixtureRun;
 nativeInstaller.paths.output=work+"installer-test.out";
 write(nativeInstaller.paths.output,"Работа установщика\r\n" + terminal);
 mid=123;
 pressSetting("compout:"+fixtureRun.id);pressSetting("compfollow:"+fixtureRun.id);
 if(componentFollow?.mid!=123)die("installer output following");
 componentFollow.next=0;
 updateComponentFollow();
 if(!componentFollow||componentFollow.next<=time())die("installer output refresh");
 pressSetting("compstop:"+fixtureRun.id);
 if(componentFollow||pending?.action?.supportAction!="installerStop"||pending.action.id!=fixtureRun.id||pending.message!=123)
  die("installer stop confirmation");
 pressSetting("componentjob");
 if(pending)die("installer stop cancellation");
 pressSetting("compinput:"+fixtureRun.id+":yes");
 pressSetting("comptext:"+fixtureRun.id);
 if(editing?.installerInput!=fixtureRun.id)die("installer text prompt");
 typeSetting("full");
 if(editing)die("installer text state");
 pressSetting("logcopyfile:all:old-fixture");
 mid=null;
 fs.unlink(nativeInstaller.paths.output);
 nativeInstaller.paths.output=installerOutputPath;installerStatus=originalInstallerStatus;
 mid=123;
 pressSetting("dfollow:0");
 if(dashboardFollow?.mid!=123)die("dashboard following");
 dashboardFollow.next=0;
 mid=null;refreshDashboard();
 if(mid!=null||!dashboardFollow||dashboardFollow.next<=time())die("dashboard refresh");
 mid=123;pressSetting("components");
 if(dashboardFollow)die("dashboard refresh left running");
 mid=null;
 print("JOURNAL COPY + INSTALLER OUTPUT + REMOVAL CONFIRMATION OK\n");
 let firstDash=dashboardSections()[0];
 if(firstDash){
  seq=937;dashboardGroupMenu(firstDash[".name"]);
  if(length(groupPicker?.tags||[])){
   seq=938;dashboardGroupDetail("937","0","0");
   if(length(nodePicker?.tags||[])){
    dashboardNode("938","0","link");
    if(!pending?.action?.dashLink)die("URI confirmation");
    pending=null;
   }
  }
  startDashboardJob();
  if(!dashboardJob||!length(dashboardJob.routes)||dashboardJob.index)die("all sections queue");
  dashboardJob=null;
 }
 print("DASHBOARD ACTIONS OK\n");
 let firstConn={id:"12345678-2222-4333-8444-555555555555",metadata:{host:"example.org",sourceIP:"192.0.2.10"},chains:["Fixture VPN/Server","Fixture VPN"]};
 let secondConn={id:"22345678-2222-4333-8444-555555555555",metadata:{host:"example.net",sourceIP:"192.0.2.20"},chains:["direct-out"]};
 let thirdConn={...firstConn,id:"32345678-2222-4333-8444-555555555555"};
 let sampleIds=[firstConn.id],filterBy={source:"192.0.2.10",route:"Fixture VPN",term:"example"};
 let c1=connectionDescription(firstConn,["Fixture VPN"]),c2=connectionDescription(secondConn,["Fixture VPN"]);
 if(c1.route!="Fixture VPN"||c2.route!="direct-out"||length(matchingConnections([c1,c2],filterBy,{}))!=1)die("monitor facets");
 let safeSet=confirmedCloseIds([firstConn,secondConn,thirdConn],{source:"192.0.2.10",term:"example"},sampleIds);
 if(length(safeSet)!=1||safeSet[0]!=firstConn.id)die("monitor confirmed intersection");
 if(length(confirmedCloseIds([secondConn,thirdConn],{source:"192.0.2.10"},sampleIds)))die("monitor fresh matches excluded");
 connectionFacet("s",false,0);connectionFacet("r",false,0);
 print("MONITOR FACETS + MATCHED CLOSE OK\n");
 let sortFixture=[{id:"old",startedAt:"2026-01-01T10:00:00Z",closed:1,upload:44,download:90},
  {id:"new",startedAt:"2026-01-01T12:00:00Z",closed:2,upload:100,download:25}];
 mid=123;
 pressSetting("connsort:download:a");
 if(sortMonitorConnections(slice(sortFixture,0),false)[0].id!="old")die("monitor download");
 pressSetting("connsort:download:c");
 if(sortMonitorConnections(slice(sortFixture,0),true)[0].id!="new")die("monitor sort direction");
 pressSetting("connsort:upload:a");
 if(sortMonitorConnections(slice(sortFixture,0),false)[0].id!="new")die("monitor upload");
 pressSetting("connsort:time:a");
 if(sortMonitorConnections(slice(sortFixture,0),false)[0].id!="new")die("monitor time");
 pressSetting("connfollow:connections:0");
 if(monitorFollow?.mid!=123)die("monitor follow");
 monitorFollow.next=0;
 mid=null;refreshMonitor();
 if(mid!=null||monitorFollow?.next<=time())die("monitor refresh");
 mid=123;pressSetting("connfacet:s:a:0");
 if(monitorFollow)die("monitor follow navigation");
 mid=null;
 print("MONITOR SORT + REFRESH OK\n");
 let scur=cursor(),sourceId=secList(scur)[0][".name"],targetId="cascade_fixture";
 if(!scur.set("forkop",targetId,"section")||!scur.set("forkop",targetId,"action","connection")||
    !scur.set("forkop",targetId,"label","Cascade fixture")||!scur.set("forkop",targetId,"enabled","1")||
    !scur.set("forkop","cascade_link","connection_link")||!scur.set("forkop","cascade_link","section",targetId)||
    !scur.set("forkop","cascade_link","name","Fixture node")||!scur.set("forkop","cascade_link","uri","socks://example.org:1080")||
    !scur.commit("forkop"))die("cascade fixture");
 let localFile=work+"subscription-fixture.txt";
 write(localFile,"socks://example.org:1080\n");
 editing={id:sourceId,routeField:"sub",until:time()+60};
 handle({update_id:944,message:{text:localFile,from:{id:int(owner)},chat:{id:int(owner),type:"private"}}});
 let localSub="sub_tg944";
 if(cursor().get("forkop",localSub,"url")!=localFile||cursor().get("forkop",localSub,"header"))die("local subscription input");
 let pressSection=function(action){
  handle({update_id:945,callback_query:{id:"fixture",data:callbackPrefix+action,from:{id:int(owner)},
   message:{message_id:123,chat:{type:"private",id:int(owner)},from:{is_bot:true}}}});
 };
 pressSection("cascadeset:"+localSub+":"+targetId);
 if(cursor().get("forkop",localSub,"detour_section")!=targetId)die("subscription cascade");
 cascadeAction("cascadeset","cascade_link",sourceId);
 if(cursor().get("forkop","cascade_link","detour_section"))die("cascade loop accepted");
 cascadeAction("cascadeset",localSub,"none");
 cascadeAction("cascadeset","cascade_link",sourceId);
 if(cursor().get("forkop","cascade_link","detour_section")!=sourceId)die("URI cascade");
 pressSection("excludemode:"+localSub);
 pressSection("excludetoggle:"+localSub+":vmess");
 if(index(listOf(cursor().get("forkop",localSub,"exclude_types")),"vmess")<0)die("protocol filter");
 setField(targetId,"destinations","regex:^api[.]example[.]org$",false);
 let validRegex=cursor().get("forkop",targetId,"destinations");
 setField(targetId,"destinations","regex:[",false);
 if(validRegex!="regex:^api[.]example[.]org$"||cursor().get("forkop",targetId,"destinations")!=validRegex)die("domain regex");
 fs.unlink(localFile);
 reset();
 print("LOCAL SUBSCRIPTIONS + CASCADES + TYPE FILTER + REGEX OK\n");
 seq=910;nativeTunnelAction("ntadd",originalSection,"wireguard");
 setNativeTunnelField({id:"tun_910",key:"address"},{text:"10.226.42.2/32"});
 seq=911;nativeTunnelAction("npadd","tun_910");
 setNativeTunnelField({id:"peer_911",key:"allowed_ips",peer:true},{text:"0.0.0.0/0 ::/0"});
 if(length(listOf(cursor().get("forkop","peer_911","allowed_ips")))!=2)die("native peer");
 nativeTunnelAction("ntdel","tun_910",null,true);
 if(cursor().get("forkop","peer_911"))die("peer cleanup");
 for(let kind in ["amneziawg","warp","tailscale","openvpn-client","openconnect"]){
  seq++;nativeTunnelAction("ntadd",originalSection,kind);
  if(cursor().get("forkop","tun_"+seq,"kind")!=kind)die("native tunnel");
 }
 for(let p in ["mixed","vless","vmess","shadowsocks","trojan","hysteria2","tuic","anytls","naive","mieru","trusttunnel"]){
  let result=clientLinks({protocol:p,public_host:"vpn.example.org",listen_port:"8443",tls_certificate_source:"custom",
   security:index(["mixed","vless","vmess","shadowsocks","mieru"],p)>=0?"none":"tls"},
   {name:"fixture",uuid:"11111111-2222-4333-8444-555555555555",password:"demo-fixture"});
  if(!length(result)||!match(result[0],/^[a-z0-9+]+:\/\//))die("client link "+p);
 }
 let previousHistory=recentClosed;
 observeConnections([{id:"closed-fixture",metadata:{host:"fixture.example.org"}}]);
 observeConnections([]);
 if(recentClosed[0]?.id!="closed-fixture")die("history");
 recentClosed=previousHistory;
 print("NATIVE TUNNELS + CLIENT LINKS + HISTORY OK\n");
 seq=930;nativeTunnelAction("ntadd",originalSection,"openvpn-client");
 let ovpnId="tun_930";
 let profile=join("\n",["client","dev tun","proto udp","remote vpn.example.org 1194","remote backup.example.org 443 tcp-client",
  "remote-cert-tls server","verify-x509-name \"VPN server\" name","auth-user-pass","tls-version-min 1.2",
  "data-ciphers AES-256-GCM:AES-128-GCM","reneg-sec 0","<ca>","-----BEGIN CERTIFICATE-----","fixture","-----END CERTIFICATE-----","</ca>"]);
 let good=parseOvpn(profile);
 if(!good.endpoint||good.remotes!=2||good.endpoint.servers[1].network!="tcp"||good.endpoint.tls.server_name!="VPN server"||
    !good.endpoint.renegotiate_disabled||!good.login||length(good.endpoint.data_ciphers)!=2)die("ovpn parse");
 for(let unsupported in ["\nup /tmp/script","\nca other.pem","\nremote-cert-tls client","\nroute 10.1.0.0 255.255.0.0","\n<tls-auth>\nincomplete"]){
  if(parseOvpn(profile+unsupported).endpoint)die("malformed profile accepted");
 }
 importOvpn(ovpnId,{text:profile});
 if(pending?.action?.ovpnJob!=ovpnId||parse(cursor().get("forkop",ovpnId,"endpoint_json")).servers)die("ovpn changed before confirmation");
 commitOvpn(pending.action);pending=null;
 if(length(parse(cursor().get("forkop",ovpnId,"endpoint_json")).servers)!=2)die("ovpn commit");
 setAdvancedTunnel({id:ovpnId,key:"data_ciphers_fallback"},{text:"AES-128-CBC"});
 if(parse(cursor().get("forkop",ovpnId,"endpoint_json")).data_ciphers_fallback!="AES-128-CBC")die("ovpn advanced");
 seq=931;nativeTunnelAction("ntadd",originalSection,"openconnect");
 let ocId="tun_931";
 setNativeTunnelField({id:ocId,key:"server"},{text:"https://vpn.example.org:444/group"});
 setAdvancedTunnel({id:ocId,key:"server_name"},{text:"vpn.example.org"});
 setAdvancedTunnel({id:ocId,key:"token_mode"},null,"0");
 setAdvancedTunnel({id:ocId,key:"token_secret"},{text:"base32:ABCDEFGH23456723"});
 setAdvancedTunnel({id:ocId,key:"form_entries"},{text:"login:realm=home"});
 let oc=parse(cursor().get("forkop",ocId,"endpoint_json"));
 if(!oc.token?.secret||oc.token.mode!="totp"||oc.tls?.server_name!="vpn.example.org"||
    oc.form_entries[0].value!="home"||oc.server!="vpn.example.org:444/group")die("openconnect advanced");
 // Additional LuCI conditional-field checks on an isolated draft.
 seq=932;nativeTunnelAction("ntadd",originalSection,"openvpn-client");
 let staticId="tun_932",staticHex="";
 for(let i=0;i<16;i++)staticHex+=sprintf("%032x",i);
 let staticPem="-----BEGIN OpenVPN Static key V1-----\n"+staticHex+"\n-----END OpenVPN Static key V1-----";
 let staticText=join("\n",["dev tun","remote 192.0.2.1 1194","ifconfig 10.250.0.2 10.250.0.1",
  "cipher AES-256-CBC","key-direction 1","<secret>",staticPem,"</secret>"]);
 let staticProfile=parseOvpn(staticText);
 if(staticProfile.error||staticProfile.endpoint?.mode!="static_key"||staticProfile.endpoint.peer_address!="10.250.0.1"||
    staticProfile.endpoint.key_direction!="client")die("static OpenVPN import");
 commitOvpn({ovpnJob:staticId,endpoint:staticProfile.endpoint});
 setAdvancedTunnel({id:staticId,key:"static_cipher"},null,"0");
 setAdvancedTunnel({id:staticId,key:"address"},{text:"10.250.0.2/32"});
 setAdvancedTunnel({id:staticId,key:"peer_address"},{text:"10.250.0.1"});
 setAdvancedTunnel({id:staticId,key:"static_key"},{text:staticPem});
 setAdvancedTunnel({id:staticId,key:"mss_fix"},{text:"0"});
 setAdvancedTunnel({id:staticId,key:"fragment"},{text:"1300"});
 setAdvancedTunnel({id:staticId,key:"ping_restart"},{text:"0"});
 let staticEndpoint=parse(cursor().get("forkop",staticId,"endpoint_json"));
 if(!staticEndpoint.mss_fix_disabled||!staticEndpoint.ping_restart_disabled||staticEndpoint.fragment!=1300||
    staticEndpoint.address?.[0]!="10.250.0.2/32"||staticEndpoint.cipher!="AES-256-CBC")die("static OpenVPN fields");
 let staticCheck=work+"static-ovpn-check.json",staticLog=work+"static-ovpn-check.log";
 staticEndpoint.tag="audit-static-ovpn";
 write(staticCheck,sprintf("%J",{endpoints:[staticEndpoint],outbounds:[{type:"direct",tag:"direct"}],route:{final:staticEndpoint.tag}}));
 if(system("sing-box check -c "+staticCheck+" >"+staticLog+" 2>&1")!=0)die("sing-box rejected static OpenVPN profile");
 fs.unlink(staticCheck);fs.unlink(staticLog);
 setAdvancedTunnel({id:staticId,key:"ovpn_mode"},null,"0");
 setAdvancedTunnel({id:staticId,key:"verify_purpose"},null,"1");
 setAdvancedTunnel({id:staticId,key:"tls_cipher"},{text:"DEFAULT"});
 setAdvancedTunnel({id:staticId,key:"ovpn_compression"},null,"3");
 setAdvancedTunnel({id:staticId,key:"renegotiate_interval"},{text:"0"});
 let tlsEndpoint=parse(cursor().get("forkop",staticId,"endpoint_json"));
 if(tlsEndpoint.mode||tlsEndpoint.static_key||tlsEndpoint.tls?.remote_certificate_tls!="none"||
    tlsEndpoint.tls?.ns_certificate_type!="server"||tlsEndpoint.tls?.cipher!="DEFAULT"||
    tlsEndpoint.compression!="lz4"||tlsEndpoint.allow_compression!="asym"||!tlsEndpoint.renegotiate_disabled)die("OpenVPN TLS options");
 setAdvancedTunnel({id:ocId,key:"browser_signin"},null,null);
 setAdvancedTunnel({id:ocId,key:"oc_compression"},null,"2");
 setAdvancedTunnel({id:ocId,key:"allow_insecure_crypto"},null,null);
 setAdvancedTunnel({id:ocId,key:"insecure"},null,null);
 let ocAdvanced=parse(cursor().get("forkop",ocId,"endpoint_json"));
 if(ocAdvanced.external_auth_disabled!=null||ocAdvanced.compression_mode!="all"||
    !ocAdvanced.allow_insecure_crypto||!ocAdvanced.tls?.insecure)die("OpenConnect conditional options");
 setAdvancedTunnel({id:ocId,key:"browser_signin"},null,null,true);
 setAdvancedTunnel({id:ocId,key:"oc_compression"},null,"1");
 setAdvancedTunnel({id:ocId,key:"insecure"},null,null,true);
 ocAdvanced=parse(cursor().get("forkop",ocId,"endpoint_json"));
 if(ocAdvanced.external_auth_disabled!==true||!ocAdvanced.compression_disabled||
    ocAdvanced.compression_mode||ocAdvanced.tls?.insecure)die("OpenConnect reset options");
 seq=933;nativeTunnelAction("ntadd",originalSection,"warp");
 let warpId="tun_933",warpKey=b64enc(serverRandom(32));
 setNativeTunnelField({id:warpId,key:"warp_profile_id"},{text:"audit-profile"});
 setNativeTunnelField({id:warpId,key:"warp_profile_auth_token"},{text:"audit-token"});
 setNativeTunnelField({id:warpId,key:"warp_profile_private_key"},{text:warpKey});
 let warpFixture=cursor().get_all("forkop",warpId);
 if(warpFixture.warp_profile_id!="audit-profile"||warpFixture.warp_profile_auth_token!="audit-token"||
    warpFixture.warp_profile_private_key!=warpKey)die("WARP manual profile fields");
 print("ADDITIONAL LUCI CONDITIONAL FIELDS OK\n");
 // End additional conditional-field checks.
 let signing=fs.popen("sing-box generate tls-keypair vpn.example.org 2>/dev/null","r");
 let pem=signing?.read("all");signing?.close();
 let ca=[],inside=false;
 for(let line in split(pem||"","\n")){
  if(line=="-----BEGIN CERTIFICATE-----")inside=true;
  if(inside)push(ca,line);
  if(line=="-----END CERTIFICATE-----")break;
 }
 if(length(ca)<3)die("certificate fixture");
 let ovpnCheck=parseOvpn(replace(profile,/fixture/,join("\n",slice(ca,1,length(ca)-1))));
 if(!ovpnCheck.endpoint)die("OpenVPN certificate fixture");
 ovpnCheck.endpoint.tag="ovpn-test";
 let checkFile=work+"ovpn-core-check.json",checkLog=work+"ovpn-core-check.log";
 write(checkFile,sprintf("%J",{endpoints:[ovpnCheck.endpoint],outbounds:[{type:"direct",tag:"direct"}],route:{final:"ovpn-test"}}));
 let coreOk=system("sing-box check -c "+checkFile+" >"+checkLog+" 2>&1")==0;
 fs.unlink(checkFile);
 if(!coreOk)die("sing-box rejected imported OpenVPN endpoint");
 fs.unlink(checkLog);
 print("OVPN IMPORT + ADVANCED OPENCONNECT OK\n");
 setConfig("disable_quic",null,"0");
 if(cursor().get("forkop","settings","disable_quic")!="1")die("settings draft");
 reset();
 seq=900;newVpn(cursor(),"mixed");
 let testServer="srv_tg900";
 seq=901;newClient(testServer,"test_client");
 if(cursor().get("forkop",testServer,"enabled")!="0"||
    length(cursor().get("forkop","cl_tg901","password")||"")<24)die("vpn draft");
 setVpn(testServer,"listen","127.0.0.1");
 setVpn(testServer,"listen_port","2089");
 if(cursor().get("forkop",testServer,"listen_port")!="2089")die("vpn port");
 vpnEditor(testServer); clientList(testServer); clientCard(testServer,"cl_tg901");
 performVpn({vpnAction:"clientdel",id:testServer,clientId:"cl_tg901"});
 if(cursor().get("forkop","cl_tg901"))die("client deletion");
 seq=902;newClient(testServer,"second");
 performVpn({vpnAction:"vpndel",id:testServer});
 if(cursor().get("forkop",testServer)||cursor().get("forkop","cl_tg902"))die("server deletion");
 reset();print("VPN DRAFT OK\n");
 seq=1900;newVpn(cursor(),"vless");
 seq=1901;newClient("srv_tg1900","fixture_client");
 pressSetting("clcfg:srv_tg1900:cl_tg1901:name");typeSetting("edited_client");
 pressSetting("clcfg:srv_tg1900:cl_tg1901:uuid");typeSetting("00000000-0000-4000-8000-000000000001");
 pressSetting("clflow:srv_tg1900:cl_tg1901:vision");
 if(cursor().get("forkop","cl_tg1901","flow"))die("invalid Vision support");
 setVpn("srv_tg1900","security","tls");
 pressSetting("clflow:srv_tg1900:cl_tg1901:vision");
 let clientEdited=cursor().get_all("forkop","cl_tg1901");
 if(clientEdited.name!="edited_client"||clientEdited.uuid!="00000000-0000-4000-8000-000000000001"||
    clientEdited.flow!="xtls-rprx-vision")die("client credentials edit");
 pressSetting("clflow:srv_tg1900:cl_tg1901:off");
 if(cursor().get("forkop","cl_tg1901","flow")!=null)die("clear Vision");
 pressSetting("clgen:srv_tg1900:cl_tg1901:uuid");
 pressSetting("clgen:srv_tg1900:cl_tg1901:name");
 let generatedClient=cursor().get_all("forkop","cl_tg1901");
 if(generatedClient.uuid==clientEdited.uuid||length(generatedClient.uuid)!=36||
    generatedClient.name==clientEdited.name)die("client generators");
 let previousPort=cursor().get("forkop","srv_tg1900","listen_port");
 pressSetting("vpnauto:srv_tg1900:listen_port");
 if(cursor().get("forkop","srv_tg1900","listen_port")==previousPort)die("port generator");
 setVpn("srv_tg1900","security","reality");
 pressSetting("vpnauto:srv_tg1900:tls_server_name");
 pressSetting("vpnauto:srv_tg1900:reality_short_id");
 let generatedServer=cursor().get_all("forkop","srv_tg1900");
 if(index(vpnServerDomains,generatedServer.tls_server_name)<0||
    !match(generatedServer.reality_short_id?.[0]||"",/^[0-9a-f]{8}$/))die("Reality generators");
 pressSetting("cfgkeygen");
 if(!match(cursor().get("forkop","settings","yacd_secret_key")||"",/^[0-9a-f]{32}$/))die("Clash key generator");
 let routeFixture={routes:[{name:"Available",result:"25 мс",checked:true},{name:"Missing",result:"Секция отсутствует в ядре"}]};
 checkRoutePage(routeFixture,0,false);
 if(index(detailText(routeFixture,"routes"),"25 мс")<0||index(detailText(routeFixture,"routes"),"Missing")<0)die("route diagnostics report");
 let report=applyRouteReport([{label:"Fixture A"},{label:"Fixture B"}],{});
 if(index(report,"Fixture A · нет в ядре")<0||index(report,"Fixture B · нет в ядре")<0)
  die("all sections after apply");
 seq=1902;newVpn(cursor(),"shadowsocks");
 pressSetting("vpnps:srv_tg1902:ssm:3");pressSetting("vpnps:srv_tg1902:ssk:generate");
 let ss=cursor().get_all("forkop","srv_tg1902");
 if(ss.shadowsocks_method!="2022-blake3-aes-256-gcm"||length(b64dec(ss.shadowsocks_psk||""))!=32)die("Shadowsocks 2022 settings");
 seq=1903;newVpn(cursor(),"mixed");pressSetting("vpnps:srv_tg1903:ma:1");
 if(cursor().get("forkop","srv_tg1903","mixed_auth_enabled")!="0")die("Mixed authentication option");
 seq=1904;newVpn(cursor(),"tailscale");pressSetting("vpntd:srv_tg1904:"+originalSection);
 let ts=cursor().get_all("forkop","srv_tg1904");
 if(ts.tailscale_detour_enabled!="1"||ts.tailscale_detour_section!=originalSection)die("Tailscale server detour");
 pressSetting("vpntd:srv_tg1904:direct");
 if(cursor().get("forkop","srv_tg1904","tailscale_detour_section")!=null)die("Tailscale direct");
 reset();print("VPN CLIENT EDIT + ROUTE DIAGNOSTICS + SERVER OPTIONS OK\n");
 seq=910;newVpn(cursor(),"hysteria2");
 let hyId="srv_tg910";
 pressSetting("vpnps:"+hyId+":cert:0");
 if(cursor().get("forkop",hyId,"tls_certificate_source")!="self_signed")die("self-signed certificate option");
 pressSetting("vpnps:"+hyId+":alpn:0");pressSetting("vpnps:"+hyId+":alpn:1");
 if(join(",",cursor().get("forkop",hyId,"tls_alpn"))!="h3,h2")die("VPN ALPN");
 pressSetting("vpnps:"+hyId+":cert:1");
 pressSetting("vpnp:"+hyId+":pem");typeSetting(join("\n",ca));
 if(cursor().get("forkop",hyId,"tls_certificate")!=join("\n",ca))die("VPN certificate input");
 pressSetting("vpnps:"+hyId+":obfs:1");
 pressSetting("vpnps:"+hyId+":bbr:2");
 pressSetting("vpnp:"+hyId+":up");typeSetting("200");
 let hy=cursor().get_all("forkop",hyId);
 if(hy.hysteria2_obfs_type!="salamander"||!match(hy.hysteria2_obfs_password||"",/^[A-Za-z0-9_-]{24}$/)||
    hy.hysteria2_bbr_profile!="conservative"||hy.hysteria2_up_mbps!="200")die("Hysteria2 options");
 seq=911;newVpn(cursor(),"tuic");
 pressSetting("vpnps:srv_tg911:cc:2");
 if(cursor().get("forkop","srv_tg911","tuic_congestion_control")!="bbr")die("TUIC congestion control");
 seq=912;newVpn(cursor(),"vless");
 pressSetting("vpnps:srv_tg912:mux:1");pressSetting("vpnps:srv_tg912:pad:1");
 let vless=cursor().get_all("forkop","srv_tg912");
 if(vless.multiplex_enabled!="1"||vless.multiplex_padding!="1")die("VPN multiplex");
 if(!sendQr("vless://00000000-0000-4000-8000-000000000000@vpn.example.org:443"))die("VPN QR PNG");
 reset();
 if(fs.readfile(live)!=original)die("VPN changes reached live config");
 print("VPN TLS + HYSTERIA2 + TUIC + MULTIPLEX + QR OK\n");
 seq=903;newVpn(cursor(),"wireguard");let tunnelId="srv_tg903";
 seq=904;newClient(tunnelId,"test_tunnel");
 let server=cursor().get_all("forkop",tunnelId),client=cursor().get_all("forkop","cl_tg904");
 if(server?.protocol!="wireguard"||!isTunnel(server)||client?.server!=tunnelId||client.wireguard_private_key)die("tunnel draft");
 setSpecial(tunnelId,"tunnel_address","10.99.0.1/24",0);
 if(listOf(cursor().get("forkop",tunnelId,"tunnel_address"))[0]!="10.99.0.1/24")die("tunnel address");
 let profile=buildTunnelProfile({...server,tunnel_address:["10.99.0.1/24"],tunnel_all_traffic:"0",wireguard_public_key:"TEST_PUBLIC"},
  {...client,wireguard_address:["10.99.0.2/32"],wireguard_private_key:"TEST_PRIVATE",wireguard_pre_shared_key:"TEST_PSK"});
 if(!profile||index(profile.data,"AllowedIPs = 10.99.0.0/24")<0)die("wireguard profile");
 seq=905;newVpn(cursor(),"openvpn");
 if(cursor().get("forkop","srv_tg905","openvpn_network")!="udp")die("openvpn draft");
 let openProfile=buildTunnelProfile({protocol:"openvpn",public_host:"vpn.example.org",listen_port:"1194",
  openvpn_network:"udp",openvpn_certificate:"FIXTURE_CA",openvpn_tls_crypt_key:"FIXTURE_TLS"},
  {name:"fixture",openvpn_certificate:"FIXTURE_CERT",openvpn_key:"FIXTURE_KEY"});
 if(!openProfile||openProfile.name!="fixture.ovpn"||index(openProfile.data,"remote vpn.example.org 1194")<0||
  index(openProfile.data,"<tls-crypt>\nFIXTURE_TLS\n</tls-crypt>")<0)die("openvpn profile");
 seq=906;newVpn(cursor(),"amneziawg");
 performVpn({vpnAction:"awggen",id:"srv_tg906"});
 if(!cursor().get("forkop","srv_tg906","amnezia_jc"))die("amnezia draft");
 seq=907;newVpn(cursor(),"tailscale");setSpecial("srv_tg907","tailscale_hostname","forkop-test",0);
 if(cursor().get("forkop","srv_tg907","tailscale_hostname")!="forkop-test")die("tailscale draft");
 reset();print("ENDPOINT DRAFT + PROFILE OK\n");
 let callbackMessage={message_id:123,chat:{type:"private",id:int(owner)},from:{is_bot:true}};
 let testReboot={update_id:401,callback_query:{id:"fixture",data:main[4][0].callback_data,from:{id:int(owner)},message:callbackMessage}};
 mid=123;handle(testReboot);
 if(!pending?.action?.reboot||pending.message!=123||!validConfirm("yes401",time())||validConfirm("yes401",time()+31))die("reboot");
 mid=124;testReboot.callback_query.data=callbackPrefix+"yes401";handle(testReboot);
 if(pending)die("reboot confirmation from another message");
 mid=123;testReboot.callback_query.data=callbackPrefix+"rebootAsk";handle(testReboot);
 testReboot.callback_query.data=callbackPrefix+"status";handle(testReboot);
 if(pending)die("reboot cancellation");
 mid=null;pending=null;
 let subActor={id:int(owner)};
 let pressSubscription=action=>handle({update_id:401,callback_query:{id:"fixture",
  data:callbackPrefix+action,from:subActor,message:callbackMessage}});
 let typeSubscription=url=>handle({update_id:401,message:{text:url,from:subActor,
  chat:callbackMessage.chat}});
 pressSubscription("subs");
 let originalTargets=subscriptionSections(cursor());
 let pickerConfig=cursor(),pickerId="audit_subscription_section";
 if(!pickerConfig.set("forkop",pickerId,"section")||
    !pickerConfig.set("forkop",pickerId,"action","connection")||
    !pickerConfig.set("forkop",pickerId,"label","Second subscription section")||
    !pickerConfig.commit("forkop"))die("subscription picker fixture");
 pressSubscription("subadd");
 if(length(subscriptionTargets?.ids||[])!=length(originalTargets)+1||
    index(subscriptionTargets.ids,pickerId)<0)die("subscription section list");
 write(draft,original);
 pressSubscription("subpick:401:0");
 if(awaiting)die("stale subscription picker");
 pressSubscription("subadd");
 if(length(originalTargets)>1)pressSubscription("subpick:401:0");
 if(!awaiting?.target||hostOf("http://x.example.org/key")||hostOf("https://127.0.0.1/key")||hostOf("https://x.example.org/key")!="x.example.org")die("input");
 typeSubscription("https://x.example.org/key");
 if(!pending?.action?.subscription||pending.action.tag!="tg401")die("confirm add");
 let sample=pending.action;
 if(hostOf("https://x.example.org/key bad")||hostOf("https://example.org:90000/path"))die("invalid accepted");
 if(!setSubscription(cursor(),sample)||setSubscription(cursor(),sample))die("add subscription");
 write(base,fs.readfile(live));write(draft,fs.readfile(live));
 let first=items(cursor(),"subscription_url")[0][".name"];
 pressSubscription("subkey:"+first);
 if(awaiting?.id!=first)die("key prompt");
 typeSubscription("https://x.example.org/key2");
 if(pending?.action?.id!=first)die("confirm change");
 if(!setSubscription(cursor(),sample))die("create again");
 sample.id="sub_tg401";sample.url+="2";
 if(!setSubscription(cursor(),sample)||cursor().get("forkop",sample.id,"url")!=sample.url)die("replace");
 reset();print("subscriptions + reboot OK\n");
 view("dashboard");
 let dashId=dashboardSections()[0][".name"];
 view("page:"+dashId+":0:0");view("page:"+dashId+":0:1");view("pick:"+seq+":0");
 view("review");view("subupdate");view("rulesupdate");
 view("allsec");
 let sid=secList(cursor())[0][".name"];
 view("cond:"+sid);
 for(let i=0;i<3;i++)view("builtin:"+sid+":"+i);
 seq=355;view("add");let id="section_tg355";
 view("route:"+id+":name");
 saveRoute({id,routeField:"name"},{text:"Test route"});
 view("routeact:"+id+":connection");
 view("route:"+id+":action");view("route:"+id+":uri");view("route:"+id+":sub");view("route:"+id+":net");
 seq=356;saveRoute({id,routeField:"uri"},{text:"socks://example.org:1080"});
 seq=357;saveRoute({id,routeField:"sub"},{text:"https://x.example.org/key2"});
 if(cursor().get("forkop",id,"label")!="Test route"||cursor().get("forkop","rt_356","section")!=id||cursor().get("forkop","sub_tg357","section")!=id)die("route settings");
 seq=358;advancedSection("gadd:"+id+":u",false);
 setGroupField({id:"grp_tg358",key:"check_interval"},"2m");
 if(cursor().get("forkop","grp_tg358","check_interval")!="2m")die("urltest");
 seq=359;advancedSection("gadd:"+id+":f",false);
 seq=360;advancedSection("gadd:grp_tg359:l",false);
 if(cursor().get("forkop","grp_tg359_a","group")!="grp_tg359"||cursor().get("forkop","grp_tg360","group")!="grp_tg359")die("fallback levels");
 setGroupField({id:"grp_tg360",key:"include_groups"},cursor().get("forkop","grp_tg358","name"));
 if(!cursor().get("forkop","grp_tg360","include_groups"))die("fallback reference");
 advancedSection("gdel:grp_tg359",true);
 if(cursor().get("forkop","grp_tg360"))die("fallback cleanup");
 addRuleReference({id,kind:"s"},{text:"https://rules.example.org/list.srs"});
 if(!cursor().get("forkop",id,"rule_set_with_subnets"))die("rule set");
 advancedSection("rulesdel:"+id+":s:0",true);
 if(cursor().get("forkop",id,"rule_set_with_subnets"))die("rule delete");
 let localRule=work+"rule-path-fixture.json",previousSeq=seq;
 write(localRule,'{"version":3,"rules":[]}');
 pressSetting("rulesadd:"+id+":r");typeSetting(localRule);
 if(index(listOf(cursor().get("forkop",id,"rule_set")),localRule)<0)die("local rule callback");
 let modeIndex=index(map(ruleModePicker.entries,e=>e.value),localRule);
 if(modeIndex<0)die("local rule mode picker");
 pressSetting("rulesmode:"+ruleModePicker.seq+":"+modeIndex);
 if(index(listOf(cursor().get("forkop",id,"rule_set_with_subnets")),localRule)<0)die("enable rule subnets");
 fs.unlink(localRule);seq=previousSeq;
 print("GROUPS + RULE SETS OK\n");
 saveJson({id,kind:"o"},{text:'{"type":"direct","tag":"test-json-out"}'});
 if(!cursor().get("forkop",id,"outbound_jsons"))die("json outbound");
 advancedForms("jsonremove",id,"o","0",true);
 saveJson({id,kind:"e"},{text:'{"type":"wireguard","tag":"test-json-tunnel"}'});
 if(!cursor().get("forkop","ep_tg360","endpoint_json"))die("json endpoint");
 advancedForms("jsonremove",id,"e","0",true);
 print("ADVANCED FORMS OK\n");
 view("routeact:"+id+":bypass");
 view("field:"+id+":destinations");editing=null;
 setField(id,"destinations","example.org 192.0.2.1",false);
 setField(id,"ports","443 8000-8100",false);
 if(!cursor().get("forkop",id,"destinations")||length(cursor().get("forkop",id,"ports"))!=2)die("conditions");
 for(let key in ["github","spotify","ua_blocked"])view("list:"+id+":"+key);
 if(length(cursor().get("forkop",id,"community_lists"))!=3)die("lists");
 print("TABS OK\n");
 view("toggle:"+id);view("act:"+id+":block");view("move:"+id);
 let originalPos=index(map(secList(cursor()),x=>x[".name"]),id);
 view("up:"+id);
 if(originalPos<1||secList(cursor())[originalPos-1][".name"]!=id)die("order");
 view("down:"+id);view("save");view("delete:"+id);sectionAction("delete:"+id,true);view("reset");view("apply");
 if(fs.readfile(live)!=fs.readfile(draft))die("unexpected diff");
 reset();print("TEST OK\n");exit(0);
}
if(mode!="run" && mode!="verify" && mode!="register")exit(2);
configure();
let me=awaitTelegram(mode=="run",api,()=>system(mode=="run"?"sleep 8":"sleep 3"));
if(!me)exit(8);
botUsername=me.result.username;
if(mode=="verify"){print(me.result.username,"\n");exit(0);}
if(mode=="register"){
 let commands=[];
 for(let row in menu())for(let b in row){
  let command=substr(b.callback_data,length(callbackPrefix));
  if(command!="router")push(commands,{command,description:b.text});
 }
 exit(api("setMyCommands",{commands})?.ok?0:9);
}
let snapshots=parse(fs.readfile(historyFile)||"");
if(type(snapshots)=="array")recentClosed=slice(snapshots,0,100);
try{reportBoot();}catch(e){}
let next=time()+90;
while(true){
 try{
  if(pending&&time()>pending.until)pending=null;
  if(awaiting&&time()>awaiting.until)awaiting=null;
  let busy=dashboardJob&&dashboardJob.index<length(dashboardJob.routes)||closeJob&&closeJob.index<length(closeJob.ids);
  let now=time(),nextRefresh=min(now+18,historyNext>now?historyNext:now+18,monitorFollow?.next??(now+18),componentFollow?.next??(now+18),dashboardFollow?.next??(now+18),logFollow?.next??(now+18));
  let pollTimeout=busy?1:max(1,nextRefresh-now);
  let res=api("getUpdates",{offset,timeout:pollTimeout,limit:10,allowed_updates:["message","callback_query"]});
  if(!res?.ok){if(res?.error_code==409)exit(10);system("sleep 8");continue;}
  for(let u in res.result){
   offset=u.update_id+1;
   if(u.message && u.message.date<started-120)continue;
   mid=u.callback_query?.message?.message_id;
   try{handle(u);}catch(err){send("Не удалось выполнить действие. Проверьте состояние Forkop.");}
   mid=null;
  }
  updateLogFollow();
  refreshMonitor();
  updateComponentFollow();
  refreshDashboard();
  advanceDashboardJob();
  advanceCloseJob();
  if(time()>=historyNext){
   historyNext=time()+12;
   observeConnections(currentConnections());
  }
  if(time()>=next){next=time()+45;reportBoot();monitor();}
 }catch(e){system("sleep 5");}
}
