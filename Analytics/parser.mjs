import {createReadStream,statSync} from 'node:fs';
import {createInterface} from 'node:readline';
import {createZstdDecompress} from 'node:zlib';

const num=x=>Number.isFinite(Number(x))?Number(x):0;
export function usage(x={}) {return {input:num(x.input_tokens??x.inputTokens),cached:num(x.cached_input_tokens??x.cachedInputTokens),output:num(x.output_tokens??x.outputTokens),reasoning:num(x.reasoning_output_tokens??x.reasoningOutputTokens),total:num(x.total_tokens??x.totalTokens)};}
export function difference(a,b){return Object.fromEntries(Object.keys(a).map(k=>[k,Math.max(0,a[k]-(b[k]??0))]));}
function duration(i,p){
 const d=i.durationMs??i.duration_ms??i.duration;
 if(typeof d==='number') return d>=0?d:null;
 if(d&&typeof d==='object')return num(d.secs)*1000+num(d.nanos)/1e6;
 if(typeof d==='string'){const n=parseFloat(d);if(Number.isFinite(n)) return d.endsWith('ms')?n:d.endsWith('s')?n*1000:null;}
 const start=p.started_at_ms??i.startedAtMs,end=p.completed_at_ms??i.completedAtMs;
 // Equal timestamps on imported nested calls are placeholders, not zero-duration measurements.
 return start!=null&&end!=null&&end>start?end-start:null;
}
function classify(i){
 const t=(i.type??'').replaceAll('_','').toLowerCase();
 if(t==='commandexecution')return {name:'exec_command',family:'Terminal'};
 if(t==='filechange')return {name:'apply_patch',family:'Files'};
 if(t==='mcptoolcall')return {name:[i.server,i.tool].filter(Boolean).join('.'),family: /cua|computer/.test(i.server??'')?'Computer use':/node_repl/.test(i.server??'')?'Code execution':'Connected tools'};
 if(t==='dynamictoolcall')return {name:[i.namespace,i.tool].filter(Boolean).join('.'),family:'Connected tools'};
 if(t==='collabagenttoolcall')return {name:i.tool??'agent',family:'Agents'};
 if(t==='websearch')return {name:'web.search',family:'Web'};
 if(t==='imageview')return {name:'view_image',family:'Images'};
 if(t==='imagegeneration')return {name:'image_generation',family:'Images'};
 if(t==='extension'){
  const kind=(i.kind??'').toLowerCase();
  if(/search|web/.test(kind))return {name:'web.'+(kind.includes('search')?'search':kind),family:'Web'};
  return {name:i.kind??'extension',family:'Connected tools'};
 }
 return null;
}
function fallbackName(p){
 const n=[p.namespace,p.name].filter(Boolean).join('.').replace(/^mcp__cua_repl\./,'cua_repl.');
 if(/^(functions\.)?(exec|wait)$/.test(n))return {name:n,family:'Orchestration',wrapper:true};
 return {name:n||p.type,family:/cua/.test(n)?'Computer use':/collaboration/.test(n)?'Agents':/web/.test(n)?'Web':/exec_command|write_stdin/.test(n)?'Terminal':/apply_patch/.test(n)?'Files':'Other tools'};
}
export async function parseLog(file,meta){
 const out={events:[],tools:[],turns:[],messages:{user:0,assistant:0},parseErrors:0,lines:0,ignoredInherited:0,tokenSource:'recorded'};
 let model=meta.model??'Unknown',effort=null,currentTurn=null,baseline=usage(),hasBaseline=false,pendingRecord=false;
 const responses=new Set(),calls=new Map(),fallbacks=new Map(),turns=new Map(),messageIDs=new Set();
 const startMs=num(meta.created_at)*1000;
 const source=createReadStream(file);
 const input=file.endsWith('.zst')?source.pipe(createZstdDecompress()):source;
 for await(const line of createInterface({input,crlfDelay:Infinity})){
  if(!line.trim())continue;
  let x;try{x=JSON.parse(line)}catch{out.parseErrors++;continue;}
  out.lines++;const p=x.payload??{},at=Date.parse(x.timestamp)||startMs;
  if(x.type==='turn_context'){model=p.model??model;effort=p.effort??p.reasoning_effort??effort;currentTurn=p.turn_id??currentTurn;}
  if(x.type==='token_usage_record'){
   const total=usage(p.thread_token_usage);baseline=total;hasBaseline=true;pendingRecord=true;
   if(p.thread_id&&p.thread_id!==meta.id){out.ignoredInherited++;continue;}
   const key=p.response_id??`${at}:${total.total}`;if(responses.has(key))continue;responses.add(key);
   const u=usage(p.usage);if(u.total>0)out.events.push({at,turn:p.turn_id??currentTurn,model,effort,...u,source:'response',response:key});
  }
  if(x.type==='event_msg'&&p.type==='token_count'&&p.info?.total_token_usage){
   const total=usage(p.info.total_token_usage);
   if(pendingRecord){pendingRecord=false;baseline=total;hasBaseline=true;continue;}
   const reset=hasBaseline&&total.total<baseline.total;
   const delta=(!hasBaseline||reset)?usage(p.info.last_token_usage??p.info.total_token_usage):difference(total,baseline);baseline=total;hasBaseline=true;
   if(at<startMs-1000){out.ignoredInherited++;continue;}
   if(delta.total>0)out.events.push({at,turn:currentTurn,model,effort,...delta,source:'counter'});
  }
  if(x.type==='event_msg'&&p.type==='task_started'){
   currentTurn=p.turn_id??currentTurn;const id=currentTurn??String(at);
   if(at>=startMs-1000)turns.set(id,{...(turns.get(id)??{}),id,startedAt:num(p.started_at)*1000||at,status:'incomplete'});
  }
  if(x.type==='event_msg'&&['task_complete','task_completed','turn_aborted'].includes(p.type)){
   const id=p.turn_id??currentTurn??String(at),previous=turns.get(id)??{};
   if(at>=startMs-1000)turns.set(id,{...previous,id,startedAt:previous.startedAt||(num(p.started_at)*1000||null),endedAt:num(p.completed_at)*1000||at,durationMs:p.duration_ms??(previous.startedAt?at-previous.startedAt:null),status:p.type==='turn_aborted'?'interrupted':'completed'});
  }
  if(at<startMs-1000)continue;
  if(x.type==='event_msg'&&p.type==='item_completed'&&p.item){
   const i=p.item,t=(i.type??'').toLowerCase(),id=i.id??`${at}:${t}`;
   if((t==='usermessage'||t==='agentmessage')&&!messageIDs.has(id)){messageIDs.add(id);out.messages[t==='usermessage'?'user':'assistant']++;}
   const c=classify(i);if(c){
    const failed=['failed','error','declined'].includes(String(i.status).toLowerCase())||i.error!=null||i.success===false||i.result?.isError===true||(i.exit_code!=null&&i.exit_code!==0)||(i.exitCode!=null&&i.exitCode!==0);
    calls.set(id,{id,at,turn:p.turn_id??currentTurn,...c,status:failed?'failed':String(i.status??'completed').toLowerCase(),durationMs:duration(i,p),source:'item',exitCode:i.exit_code??i.exitCode??null});
   }
  }
  if(x.type==='response_item'&&['function_call','custom_tool_call','web_search_call','image_generation_call'].includes(p.type)){
   const id=p.call_id??p.id??String(at);fallbacks.set(id,{id,at,turn:currentTurn,...fallbackName(p),status:'unknown',durationMs:null,source:'call'});
  }
  if(x.type==='response_item'&&['function_call_output','custom_tool_call_output'].includes(p.type)){
   const f=fallbacks.get(p.call_id??p.id);if(f){const output=typeof p.output==='string'?p.output:JSON.stringify(p.output??'');
    f.status=/"isError"\s*:\s*true/.test(output)?'failed':'returned';
    // Raw call timestamps include waiting and are not a reliable tool duration.
   }
  }
 }
 // Persisted item entries are authoritative. Raw calls are fallback coverage;
 // code-mode wrappers remain explicitly marked to avoid pretending they are tools.
 out.tools=[...calls.values(),...[...fallbacks.values()].filter(x=>!calls.has(x.id))];
 out.turns=[...turns.values()];
 out.total=out.events.reduce((a,e)=>{for(const k of ['total','input','cached','output','reasoning'])a[k]+=e[k];return a;},usage());
 out.fileBytes=statSync(file).size;
 return out;
}
