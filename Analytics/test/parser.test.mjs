import {test} from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,writeFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {zstdCompressSync} from 'node:zlib';
import {parseLog} from '../parser.mjs';
const stamp='2026-11-11T15:00:00.000Z',created=Date.parse(stamp)/1000;
const meta={id:'session-1',created_at:created,model:'gpt-test'};
const record=(type,payload,timestamp=stamp)=>({timestamp,type,payload});
const u=(i,o,c=0,r=0)=>({input_tokens:i,output_tokens:o,cached_input_tokens:c,reasoning_output_tokens:r,total_tokens:i+o});
async function run(rows,compressed=false){const dir=await mkdtemp(join(tmpdir(),'aiusage-test-'));const file=join(dir,'test.jsonl'+(compressed?'.zst':''));try{const text=rows.map(x=>typeof x==='string'?x:JSON.stringify(x)).join('\n')+'\n';await writeFile(file,compressed?zstdCompressSync(text):text);return await parseLog(file,meta)}finally{await rm(dir,{recursive:true,force:true})}}
test('modern response plus cumulative event counts once; subsets do not inflate total',async()=>{
 const total=u(100,20,70,5),r=record('token_usage_record',{thread_id:meta.id,response_id:'r1',usage:total,thread_token_usage:total});
 const got=await run([r,record('event_msg',{type:'token_count',info:{total_token_usage:total,last_token_usage:total}}),r]);
 assert.equal(got.events.length,1);assert.deepEqual(got.total,{input:100,cached:70,output:20,reasoning:5,total:120});
});
test('legacy cumulative counters produce deltas and repeated counters add no tokens',async()=>{
 const rows=[u(100,10),u(100,10),u(200,25)].map(t=>record('event_msg',{type:'token_count',info:{total_token_usage:t}}));
 const got=await run(rows);assert.equal(got.events.length,2);assert.equal(got.total.total,225);
});
test('legacy history followed by modern records preserves early tokens without duplicate counts',async()=>{
 const got=await run([record('event_msg',{type:'token_count',info:{total_token_usage:u(100,10)}}),record('token_usage_record',{thread_id:meta.id,response_id:'r2',usage:u(40,5),thread_token_usage:u(140,15)}),record('event_msg',{type:'token_count',info:{total_token_usage:u(140,15)}})]);
 assert.equal(got.total.total,155);
});
test('copied parent responses and pre-creation counters are excluded',async()=>{
 const got=await run([record('token_usage_record',{thread_id:'parent',response_id:'parent-r',usage:u(100,10),thread_token_usage:u(100,10)}),record('event_msg',{type:'token_count',info:{total_token_usage:u(100,10)}},'2026-11-10T15:00:00.000Z'),record('token_usage_record',{thread_id:meta.id,response_id:'own-r',usage:u(20,5),thread_token_usage:u(120,15)})]);
 assert.equal(got.total.total,25);assert.ok(got.ignoredInherited>=1);
});
test('item and raw call with same id are deduplicated, and durations preserve missing data',async()=>{
 const item={type:'McpToolCall',id:'call1',server:'drive',tool:'search',status:'failed',duration:{secs:2,nanos:500000000}};
 const got=await run([record('response_item',{type:'function_call',call_id:'call1',name:'search'}),record('event_msg',{type:'item_completed',item,started_at_ms:1,completed_at_ms:1}),record('event_msg',{type:'item_completed',item}),record('event_msg',{type:'item_completed',item:{type:'CommandExecution',id:'call2',status:'completed'},started_at_ms:2,completed_at_ms:2})]);
 assert.equal(got.tools.length,2);assert.equal(got.tools[0].durationMs,2500);assert.equal(got.tools[0].status,'failed');assert.equal(got.tools[1].durationMs,null);
});
test('compressed archives and malformed lines are handled explicitly',async()=>{
 const got=await run([record('event_msg',{type:'token_count',info:{total_token_usage:u(40,3)}}),'not json'],true);
 assert.equal(got.total.total,43);assert.equal(got.parseErrors,1);
});
test('terminal nonzero exit records a failure; orchestration wrappers remain distinguishable',async()=>{
 const got=await run([record('event_msg',{type:'item_completed',item:{type:'CommandExecution',id:'c1',status:'completed',exit_code:1}}),record('response_item',{type:'custom_tool_call',call_id:'c2',name:'exec'})]);
 assert.equal(got.tools[0].status,'failed');assert.equal(got.tools[1].wrapper,true);
});
test('counter resets count the new response and exclude inherited initial totals',async()=>{
 const got=await run([record('event_msg',{type:'token_count',info:{total_token_usage:u(10000,100),last_token_usage:u(100,10)}}),record('event_msg',{type:'token_count',info:{total_token_usage:u(200,20),last_token_usage:u(200,20)}})]);
 assert.equal(got.total.total,330);
});
test('modern record and differing UI counter still represent one response',async()=>{
 const got=await run([record('token_usage_record',{thread_id:meta.id,response_id:'r',usage:u(100,20),thread_token_usage:u(100,20)}),record('event_msg',{type:'token_count',info:{total_token_usage:u(100000,10000),last_token_usage:u(100,20)}})]);
 assert.equal(got.total.total,120);
});
