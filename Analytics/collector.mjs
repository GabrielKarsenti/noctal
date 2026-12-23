import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import {spawn} from 'node:child_process';
import {createInterface} from 'node:readline';
import {DatabaseSync} from 'node:sqlite';
import {parseLog} from './parser.mjs';
import {importChatGPT, readChatGPT} from './chatgpt.mjs';
import {buildUsageSummary, buildClaudeSummary} from './usage-summary.mjs';
import {readClaude, readClaudeChats, importClaude, readClaudeLimits} from './claude.mjs';

const root=process.env.AI_USAGE_DATA_DIR??path.join(os.homedir(),'Library','Application Support','AI Usage');
fs.mkdirSync(root,{recursive:true,mode:0o700});
const codexHome=process.env.CODEX_HOME??path.join(os.homedir(),'.codex');
const cliCandidates=['/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex','/Applications/Codex.app/Contents/Resources/codex','/opt/homebrew/bin/codex'];
const cli=cliCandidates.find(p=>fs.existsSync(p));
export function accountRequest(requests,timeoutMs=20000){
 if(process.env.NOCTAL_OFFLINE==="1")return Promise.reject(new Error("Offline review · cached account data"));
 return new Promise((resolve,reject)=>{
  if(!cli)return reject(new Error('The ChatGPT app or Codex CLI is required for live account data.'));
  const proc=spawn(cli,['app-server','--listen','stdio://'],{stdio:['pipe','pipe','ignore']});
  const results={};let finished=false;
  const finish=(err)=>{if(finished)return;finished=true;clearTimeout(timer);proc.stdin.end();proc.kill();err?reject(err):resolve(results)};
  const timer=setTimeout(()=>finish(new Error('Account refresh timed out. Open ChatGPT and check your connection.')),timeoutMs);
  proc.on('error',e=>finish(e));proc.on('exit',()=>{if(!finished)finish(new Error('Account connection ended before returning data.'))});
  proc.stdin.on('error',()=>{});
  const send=x=>{if(!proc.stdin.destroyed)proc.stdin.write(JSON.stringify(x)+'\n')};
  createInterface({input:proc.stdout}).on('line',line=>{
   let m;try{m=JSON.parse(line)}catch{return;}
   if(m.id===0){if(m.error)return finish(new Error(m.error.message));send({method:'initialized',params:{}});requests.forEach((r,i)=>send({id:i+1,method:r.method,...(r.params?{params:r.params}:{})}));}
   else if(typeof m.id==='number'&&m.id>0&&m.id<=requests.length){results[requests[m.id-1].key]=m.error?{error:m.error.message}:m.result;if(Object.keys(results).length===requests.length)finish();}
  });
  send({id:0,method:'initialize',params:{clientInfo:{name:'noctal_ai_usage',title:'AI Usage',version:'1.0.0'},capabilities:{experimentalApi:true}}});
 });
}
function cacheDB(){const db=new DatabaseSync(path.join(root,'analytics.sqlite'));db.exec('PRAGMA journal_mode=WAL; CREATE TABLE IF NOT EXISTS files (id TEXT PRIMARY KEY, path TEXT, size INTEGER, mtime REAL, version INTEGER, data TEXT);');return db;}
function stateDB(){
 const candidates=fs.readdirSync(codexHome).filter(n=>/^state_\d+\.sqlite$/.test(n)).sort((a,b)=>parseInt(b.split('_')[1])-parseInt(a.split('_')[1]));
 if(!candidates.length)throw new Error('No local Codex history database was found.');
 return new DatabaseSync(path.join(codexHome,candidates[0]),{readOnly:true});
}
async function readAccount(request=accountRequest){
 const accountFile=path.join(root,'account.json');
 try{
  const r=await request([{key:'usage',method:'account/usage/read'},{key:'limits',method:'account/rateLimits/read',params:{excludeResetCreditDetails:true}}]);
  if(r.usage?.error&&r.limits?.error)throw new Error('Account usage is unavailable. Sign in through ChatGPT and refresh.');
  const account={...r,updatedAt:Date.now()},temporary=`${accountFile}.${process.pid}.tmp`;
  fs.writeFileSync(temporary,JSON.stringify(account),{mode:0o600});fs.renameSync(temporary,accountFile);
  return {account,accountError:null};
 }catch(e){
  let account=null;try{account=JSON.parse(fs.readFileSync(accountFile,'utf8'))}catch{}
  return {account,accountError:e.message};
 }
}
const readLimits=()=>readClaudeLimits(root,process.env.NOCTAL_OFFLINE==="1" ? {signIn:()=>{throw new Error("Offline review · cached usage");}} : {});
async function scan(){
 const accountPromise=readAccount();
 const claudeLimitsPromise=readLimits();
 const db=stateDB(),cache=cacheDB();
 const rows=db.prepare("SELECT id,rollout_path,created_at,updated_at,COALESCE(NULLIF(name,''),NULLIF(title,''),'Untitled chat') AS title,model,tokens_used,archived,source,thread_source,agent_path,cwd FROM threads ORDER BY updated_at DESC").all();db.close();
 for(const row of rows){
  const title=String(row.title).replace(/sk-[A-Za-z0-9_-]{16,}/g,'[redacted key]').split('\n').map(x=>x.trim()).find(Boolean)??'Untitled chat';
  row.title=/^[\[{]/.test(title)?'Untitled chat':title.slice(0,180);
 }
 const chats=[],errors=[];let parsed=0,cached=0;
 const get=cache.prepare('SELECT * FROM files WHERE id=?'),put=cache.prepare('INSERT OR REPLACE INTO files VALUES(?,?,?,?,?,?)');
 for(const row of rows){
  try{
   const file=fs.existsSync(row.rollout_path)?row.rollout_path:row.rollout_path+'.zst';
   const stat=fs.statSync(file),old=get.get(row.id);let data;
   if(old&&old.size===stat.size&&old.mtime===stat.mtimeMs&&old.version===5){data=JSON.parse(old.data);cached++;}
   else {data=await parseLog(file,row);put.run(row.id,file,stat.size,stat.mtimeMs,5,JSON.stringify(data));parsed++;}
   chats.push({...row,rollout_path:undefined,cwd:undefined,project:path.basename(row.cwd),...data});
  }catch(e){errors.push({id:row.id,message:e.code==='ENOENT'?'Local history file is missing.':e.message});chats.push({...row,rollout_path:undefined,cwd:undefined,project:path.basename(row.cwd),events:[],tools:[],turns:[],messages:{user:0,assistant:0},total:null,missing:true});}
 }
 let claude;
 try { claude = readClaude(cache); }
 catch (e) { claude = { sessions: [], history: null, errors: [], error: 'Claude usage could not be read: ' + e.message }; }
 cache.close();const {account,accountError}=await accountPromise;
 let chatgpt;
 try { chatgpt = readChatGPT(root); }
 catch { chatgpt = { chats: [], error: 'The ChatGPT history index could not be read.' }; }
 let claudeChats;
 try { claudeChats = readClaudeChats(root); }
 catch { claudeChats = { chats: [], error: 'The Claude chat index could not be read.' }; }
 const updatedAt = Date.now();
 const claudeLimits = await claudeLimitsPromise;
 claude.limits = claudeLimits.limits; claude.limitsError = claudeLimits.error;
 const usageSummary = { ...buildUsageSummary(account, accountError, chats, updatedAt),
  claude: buildClaudeSummary(claudeLimits.limits, claudeLimits.error, claude.sessions ?? [], updatedAt) };
 return {version:1,updatedAt,account,accountError,chats,chatgpt,claude,claudeChats,usageSummary,coverage:{rows:rows.length,parsed,cached,errors},timezone:Intl.DateTimeFormat().resolvedOptions().timeZone};
}
const command=process.argv[2]??'scan';
if(command==='scan'){
 try{const result=await scan();process.stdout.write(JSON.stringify(result));}catch(e){process.stdout.write(JSON.stringify({error:e.message}));process.exitCode=1;}
}else if(command==='limits'){
 // Only the two plan limits, for an iPhone that was just opened. Reads no chats.
 const [codex,claude]=await Promise.all([readAccount(),readLimits()]);
 process.stdout.write(JSON.stringify({codex:!codex.accountError&&!codex.account?.limits?.error,claude:!claude.error}));
}else if(command==='detail'){
 const id=process.argv[3];if(!/^[a-f0-9-]{20,50}$/i.test(id??''))throw new Error('Invalid chat identifier.');
 try{const result=await accountRequest([{key:'usage',method:'account/usage/read',params:{threadId:id}}]);process.stdout.write(JSON.stringify(result));}catch(e){process.stdout.write(JSON.stringify({error:e.message}));}
} else if (command === 'import-claude') {
 try { process.stdout.write(JSON.stringify({ ...importClaude(root, process.argv.slice(3)), claudeChats: readClaudeChats(root) })); }
 catch (error) { process.stdout.write(JSON.stringify({ error: error.message })); process.exitCode = 1; }
} else if (command === 'import-chatgpt') {
 try { process.stdout.write(JSON.stringify({ ...importChatGPT(root, process.argv.slice(3)), chatgpt: readChatGPT(root) })); }
 catch (error) { process.stdout.write(JSON.stringify({ error: error.message })); process.exitCode = 1; }
}
