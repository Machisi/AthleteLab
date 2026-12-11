import {test,beforeEach} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {readFileSync} from 'node:fs';
import {createHandler,signOAuth,b64} from '../worker/index.js';
class DB {
 constructor(){this.db=new DatabaseSync(':memory:');this.db.exec(readFileSync(new URL('../drizzle/0000_native.sql',import.meta.url),'utf8'));}
 prepare(sql){const db=this.db;let args=[];const wrap={bind(...v){args=v;return wrap;},async first(){return db.prepare(sql).get(...args)||null;},async run(){return db.prepare(sql).run(...args);}};return wrap;}
 async batch(statements){this.db.exec('BEGIN');try{const results=[];for(const s of statements)results.push(await s.run());this.db.exec('COMMIT');return results;}catch(e){this.db.exec('ROLLBACK');throw e;}}
}
let env,handler,now,mode,requestIndex,called;
beforeEach(()=>{env={DB:new DB(),ENCRYPTION_KEY:Buffer.alloc(32,7).toString('base64'),ADMIN_TOKEN:'admin-secret'};now=1794657600;mode='food';requestIndex=0;called=[];handler=createHandler({clock:()=>now,fetcher:async(url,init)=>{called.push({url,init});if(url.endsWith('/request_token'))return new Response('oauth_token=request-'+(++requestIndex)+'&oauth_token_secret=secret');if(url.endsWith('/access_token'))return new Response('oauth_token=access&oauth_token_secret=private-secret');if(mode==='timeout')throw new Error('network');if(mode==='quota')return new Response('',{status:429});if(mode==='malformed')return Response.json({bad:true});if(mode==='apierror')return Response.json({error:{code:5}});return Response.json({food_entries:mode==='empty'?{}:{food_entry:{food_entry_id:'42',food_entry_name:'Alimento',calories:'250',protein:'12',carbohydrate:'30',fat:'8'}}});}});});
async function request(path,{method='GET',token,json}={}){return handler(new Request('https://api.test'+path,{method,headers:{...(token?{Authorization:'Bearer '+token}:{}),...(json?{'Content-Type':'application/json'}:{})},...(json?{body:JSON.stringify(json)}:{})}),env);}
async function configure(){return request('/internal/configure',{method:'POST',token:'admin-secret',json:{provider:'fatsecret',id:'consumer-key',secret:'consumer-secret'}});}
async function login(key='a'){const r=await request('/auth/device',{method:'POST',json:{installation_key:key.repeat(64)}});assert.equal(r.status,200);return (await r.json()).token;}
async function connect(token){const r=await request('/api/connect/fatsecret',{method:'POST',token});assert.equal(r.status,200);const url=new URL((await r.json()).url);assert.equal(url.host,'authentication.fatsecret.com');return url.searchParams.get('oauth_token');}
async function authorize(){await configure();const token=await login();const pending=await connect(token);const r=await request('/oauth/fatsecret/callback?'+new URLSearchParams({oauth_token:pending,oauth_verifier:'approved'}));assert.ok(r.headers.get('location').includes('success=1'));return token;}
const sync=token=>request('/api/sync',{method:'POST',token,json:{date:'2026-11-14'}});
test('no unprotected data access',async()=>assert.equal((await sync()).status,401));
test('admin configuration is protected',async()=>assert.equal((await request('/internal/configure',{method:'POST',token:'wrong',json:{}})).status,403));
test('invalid installation rejected',async()=>assert.equal((await request('/auth/device',{method:'POST',json:{installation_key:'x'}})).status,400));
test('missing credentials gives explicit failure',async()=>{const token=await login();assert.equal((await request('/api/connect/fatsecret',{method:'POST',token})).status,503);});
test('complete authorization and food sync',async()=>{const token=await authorize();const r=await sync(token);assert.equal(r.status,200);const v=await r.json();assert.equal(v.meals[0].calories,250);assert.equal(v.mealStatus,'complete');assert.equal(v.connections.fatsecret,true);assert.ok(r.headers.get('cache-control').includes('no-store'));assert.equal(called.find(c=>c.url.endsWith('/access_token')).init.method,undefined);assert.ok(called.find(c=>c.url.endsWith('/access_token')).init.headers.Authorization.includes('oauth_verifier="approved"'));});
test('device isolation',async()=>{const a=await authorize(),b=await login('b');assert.equal((await (await sync(b)).json()).meals.length,0);await request('/api/connections/fatsecret',{method:'DELETE',token:b});assert.equal((await (await sync(a)).json()).meals.length,1);});
test('token encrypted at rest and raw login tokens absent',async()=>{const token=await authorize();const rows=env.DB.db.prepare('SELECT value FROM native_secrets').all();assert.ok(rows.every(r=>!r.value.includes('private-secret')&&!r.value.includes('consumer-secret')));assert.ok(!JSON.stringify(env.DB.db.prepare('SELECT * FROM native_sessions').all()).includes(token));});
test('callback replay rejected',async()=>{await authorize();assert.equal((await request('/oauth/fatsecret/callback?oauth_token=request-1&oauth_verifier=approved')).status,400);});
test('expired callback rejected',async()=>{await configure();const a=await login(),id=await connect(a);now+=601;assert.equal((await request('/oauth/fatsecret/callback?oauth_token='+id+'&oauth_verifier=ok')).status,400);});
test('cancel returns to app without connecting',async()=>{await configure();const a=await login(),id=await connect(a);const r=await request('/oauth/fatsecret/callback?denied='+id);assert.ok(r.headers.get('location').includes('success=0'));assert.equal((await (await sync(a)).json()).connections.fatsecret,false);});
test('disconnect invalidates pending authorization',async()=>{await configure();const a=await login(),id=await connect(a);await request('/api/connections/fatsecret',{method:'DELETE',token:a});assert.equal((await request('/oauth/fatsecret/callback?oauth_token='+id+'&oauth_verifier=ok')).status,400);});
test('logout revokes session',async()=>{const a=await login();await request('/api/logout',{method:'POST',token:a});assert.equal((await sync(a)).status,401);});
test('expired session rejected',async()=>{const a=await login();now+=7*86400+1;assert.equal((await sync(a)).status,401);});
test('food day is not shifted by timezone',async()=>{const a=await authorize();await sync(a);const url=new URL(called.find(c=>c.url.includes('/food-entries/')).url);assert.equal(url.searchParams.get('date'),'20771');});
test('impossible calendar date rejected',async()=>{const a=await login();assert.equal((await request('/api/sync',{method:'POST',token:a,json:{date:'2026-02-31'}})).status,400);});
for(const value of ['timeout','quota','malformed','apierror'])test('provider '+value+' preserves explicit error state',async()=>{const a=await authorize();mode=value;const r=await sync(a);assert.equal(r.status,200);const v=await r.json();assert.equal(v.mealStatus,'error');assert.equal(v.warnings.length,1);});
test('empty diary is complete, not a failed fetch',async()=>{const a=await authorize();mode='empty';const v=await (await sync(a)).json();assert.equal(v.mealStatus,'complete');assert.deepEqual(v.meals,[]);});
test('rate limits connect attempts',async()=>{await configure();const a=await login();for(let i=0;i<8;i++)await connect(a);assert.equal((await request('/api/connect/fatsecret',{method:'POST',token:a})).status,429);});
test('OAuth signature agrees with the RFC5849 worked example',async()=>{const v=await signOAuth('http://photos.example.net/photos?file=vacation.jpg&size=original','GET',{id:'dpf43f3p2l4k3l03',secret:'kd94hf93k423kf44'},{oauth_token:'nnch734d00sl2jdk',oauth_token_secret:'pfkkdhi9sl3r4s00'},{oauth_nonce:'kllo9940pd9333jh'},1191242096);const match=v.match(/oauth_signature="([^"]+)"/);assert.equal(decodeURIComponent(match[1]),'tR3+Ty81lMeYAr/Fid0kMTYa/WM=');});
test('proxy authorization keeps Consumer Key/Secret exclusively on private website',async()=>{
 env.FATSECRET_PROXY_TOKEN='proxy-test-token';env.FATSECRET_PROXY_GATE='gate-test-token';
 const actions=[];
 handler=createHandler({clock:()=>now,fetcher:async(url,init)=>{
  assert.equal(url,'https://athlete-lab-marc.grittylion20.chatgpt.site/api/native-fatsecret');
  assert.equal(init.headers.Authorization,'Bearer proxy-test-token');
  const input=JSON.parse(init.body);actions.push(input.action);
  assert.ok(!JSON.stringify(input).includes('consumer-secret'));
  if(input.action==='request_token')return Response.json({oauth_token:'request-proxy',oauth_token_secret:'per-user-request-secret'});
  if(input.action==='access_token')return Response.json({oauth_token:'access-proxy',oauth_token_secret:'per-user-access-secret'});
  if(input.action==='diary')return Response.json({food_entries:{food_entry:{food_entry_id:'7',calories:'123'}}});
  return Response.json({configured:true});
 }});
 const a=await login(),b=await login('b');const id=await connect(a);
 const callback=await request('/oauth/fatsecret/callback?oauth_token='+id+'&oauth_verifier=approved');
 assert.ok(callback.headers.get('location').includes('success=1'));
 const food=await (await sync(a)).json();assert.equal(food.mealStatus,'complete');assert.equal(food.meals[0].calories,123);
 assert.deepEqual(actions,['request_token','access_token','diary']);
 assert.equal((await (await sync(b)).json()).meals.length,0);
 assert.equal(env.DB.db.prepare("SELECT count(*) as count FROM native_secrets WHERE owner='system'").get().count,0);
});
test('proxy failure cannot mark account connected',async()=>{
 env.FATSECRET_PROXY_TOKEN='proxy';env.FATSECRET_PROXY_GATE='gate';
 handler=createHandler({clock:()=>now,fetcher:async()=>new Response('',{status:502})});
 const a=await login();assert.equal((await request('/api/connect/fatsecret',{method:'POST',token:a})).status,502);
 assert.equal((await (await sync(a)).json()).connections.fatsecret,false);
});
test('meal categories, serving details and duplicates survive diary normalization',async()=>{
 const a=await authorize();
 handler=createHandler({clock:()=>now,fetcher:async()=>Response.json({food_entries:{food_entry:[
  {food_entry_id:'1',meal:'Breakfast',food_entry_name:'Tostadas',food_entry_description:'2 rebanadas',calories:'200',protein:'10',carbohydrate:'30',fat:'4'},
  {food_entry_id:'2',meal:'breakfast',calories:'50',protein:'3'},
  {food_entry_id:'3',meal:'Lunch',calories:'400'},
  {food_entry_id:'4',meal:'Dinner',calories:'300'},
  {food_entry_id:'5',meal:'Other',calories:'100'},
  {food_entry_id:'6',meal:'unknown',calories:'20'},
  {food_entry_id:'1',meal:'Breakfast',calories:'200'}
 ]}})});
 const value=await (await sync(a)).json();
 assert.equal(value.mealStatus,'complete');assert.equal(value.meals.length,6);
 assert.deepEqual(value.meals.map(e=>e.mealType),['breakfast','breakfast','lunch','dinner','other','other']);
 assert.equal(value.meals[0].servingDescription,'2 rebanadas');
 assert.equal(value.meals.filter(e=>e.mealType==='breakfast').reduce((n,e)=>n+e.calories,0),250);
 assert.equal(value.meals.reduce((n,e)=>n+e.calories,0),1070);
});
import {issueHevyCode,redeemHevyCode} from '../../AthleteLabWeb/lib/hevy-pairing.ts';
function pairingFixture(){
 const db=new DB();db.db.exec('CREATE TABLE athlete_connections(owner TEXT,provider TEXT,encrypted TEXT,updated INTEGER,PRIMARY KEY(owner,provider))');
 env.FATSECRET_PROXY_TOKEN='private-server-secret';env.FATSECRET_PROXY_GATE='private-site-gate';
 handler=createHandler({clock:()=>now,fetcher:async(url,init)=>{
  assert.equal(url,'https://athlete-lab-marc.grittylion20.chatgpt.site/api/native-hevy');assert.equal(init.redirect,'manual');
  const input=JSON.parse(init.body);
  if(input.action==='redeem'){
   const owner=await redeemHevyCode(db,input.code,now*1000);
   return owner?Response.json({owner}):Response.json({error:'Código inválido'},{status:400});
  }
  return Response.json({sessions:[{id:'hevy-real-format',date:'2026-11-13T07:00:00Z',minutes:45,source:'Hevy',sport:'Fuerza',title:input.owner,detail:'Remo\n1- 10 reps · 30 kg'}],lastImportAt:'2026-11-03T19:24:22Z'});
 }});return db;
}
test('Hevy pairing reads website import without any ChatGPT browser redirect',async()=>{
 const db=pairingFixture(),a=await login(),b=await login('b');
 const issued=await issueHevyCode(db,'private-owner',now*1000);
 const r=await request('/api/connect/hevy',{method:'POST',token:a,json:{code:issued.code.toLowerCase()}});
 assert.equal(r.status,200);const result=await r.json();assert.equal(result.connected,true);assert.equal(result.url,undefined);
 const data=await (await sync(a)).json();assert.equal(data.connections.hevy,true);assert.equal(data.hevyStatus,'complete');assert.ok(data.sessions[0].detail.includes('30 kg'));
 assert.equal((await (await sync(b)).json()).connections.hevy,false);
 assert.equal((await request('/api/connect/hevy',{method:'POST',token:b,json:{code:issued.code}})).status,400);
});
test('Hevy pairing code is hashed, expires, cannot be guessed or redeemed twice',async()=>{
 const db=pairingFixture();const issued=await issueHevyCode(db,'private-owner',now*1000);
 assert.ok(!JSON.stringify(db.db.prepare('SELECT * FROM athlete_connections').all()).includes(issued.code));
 assert.equal(await redeemHevyCode(db,'FFFFFFFFFFFF',now*1000),null);
 assert.equal(await redeemHevyCode(db,issued.code,(now+86401)*1000),null);
 const code=await issueHevyCode(db,'private-owner',now*1000);
 const [one,two]=await Promise.all([redeemHevyCode(db,code.code,now*1000),redeemHevyCode(db,code.code,now*1000)]);
 assert.equal([one,two].filter(Boolean).length,1);
});
test('Hevy malformed code and disconnect do not expose private workouts',async()=>{
 const db=pairingFixture(),a=await login();
 assert.equal((await request('/api/connect/hevy',{method:'POST',token:a,json:{code:'bad'}})).status,400);
 const code=await issueHevyCode(db,'private-owner',now*1000);
 await request('/api/connect/hevy',{method:'POST',token:a,json:{code:code.code}});
 await request('/api/connections/hevy',{method:'DELETE',token:a});
 const data=await (await sync(a)).json();assert.equal(data.connections.hevy,false);assert.equal(data.sessions.length,0);
});
test('Hevy pairing limits attempts across installations',async()=>{
 pairingFixture();for(let i=0;i<12;i++){
 const a=await login((i%2?'a':'b'));assert.equal((await request('/api/connect/hevy',{method:'POST',token:a,json:{code:'FFFFFFFFFFFF'}})).status,400);
 }
 const a=await login('c');assert.equal((await request('/api/connect/hevy',{method:'POST',token:a,json:{code:'FFFFFFFFFFFF'}})).status,429);
});
test('fast nutrition endpoint fetches only food and validates the selected date',async()=>{
 const a=await authorize();called=[];
 const r=await request('/api/nutrition',{method:'POST',token:a,json:{date:'2026-11-13'}});
 const value=await r.json();assert.equal(r.status,200);assert.equal(value.mealStatus,'complete');assert.equal(value.meals[0].calories,250);
 assert.equal(called.length,1);assert.ok(called[0].url.includes('food-entries'));assert.equal(new URL(called[0].url).searchParams.get('date'),'20770');
 assert.equal((await request('/api/nutrition',{method:'POST',token:a,json:{date:'2026-02-31'}})).status,400);
});
test('full sync can omit food, avoiding duplicated provider queries',async()=>{
 const a=await authorize();called=[];
 const value=await (await request('/api/sync',{method:'POST',token:a,json:{date:'2026-11-15',includeNutrition:false}})).json();
 assert.equal(called.length,0);assert.equal(value.connections.fatsecret,true);assert.deepEqual(value.meals,[]);
});
test('fast nutrition reports upstream failure separately from an empty day',async()=>{
 const a=await authorize();mode='quota';
 const value=await (await request('/api/nutrition',{method:'POST',token:a,json:{date:'2026-11-15'}})).json();
 assert.equal(value.connected,true);assert.equal(value.mealStatus,'error');assert.ok(value.error);
 mode='empty';const empty=await (await request('/api/nutrition',{method:'POST',token:a,json:{date:'2026-11-15'}})).json();
 assert.equal(empty.mealStatus,'complete');assert.deepEqual(empty.meals,[]);
});


test('deleting a device removes all its sessions and pending credentials only for that device', async () => {
 const a = await authorize();
 const parallelSession = await login();
 const b = await login('b');
 const bPending = await connect(b);
 const aPending = await connect(a);
 assert.equal((await request('/api/device', {method:'DELETE'})).status, 401);
 assert.equal((await request('/api/device', {method:'DELETE', token:a})).status, 200);
 assert.equal((await sync(a)).status, 401);
 assert.equal((await sync(parallelSession)).status, 401);
 assert.equal((await request('/oauth/fatsecret/callback?oauth_token='+aPending+'&oauth_verifier=ok')).status, 400);
 assert.equal((await sync(b)).status, 200);
 const otherCallback = await request('/oauth/fatsecret/callback?oauth_token='+bPending+'&oauth_verifier=ok');
 assert.match(otherCallback.headers.get('location'), /success=1/);
 assert.equal((await (await sync(b)).json()).connections.fatsecret, true);
});

for (const stage of ['request_token', 'access_token']) {
 test('disconnect cancels FatSecret during '+stage, async () => {
  await configure();
  const token = await login();
  const pending = stage === 'access_token' ? await connect(token) : null;
  let unblock, entered;
  const started = new Promise(resolve => { entered = resolve; });
  const waitForUpstream = new Promise(resolve => { unblock = resolve; });
  handler = createHandler({clock:()=>now,fetcher:async () => {
   entered();
   await waitForUpstream;
   return new Response('oauth_token=late-token&oauth_token_secret=late-secret');
  }});
  const inProgress = pending
   ? request('/oauth/fatsecret/callback?oauth_token='+pending+'&oauth_verifier=ok')
   : request('/api/connect/fatsecret',{method:'POST',token});
  await started;
  try { assert.equal((await request('/api/connections/fatsecret',{method:'DELETE',token})).status, 200); }
  finally { unblock(); }
  const response = await inProgress;
  if (pending) assert.match(response.headers.get('location'), /success=0/);
  else assert.equal(response.status, 409);
  assert.equal((await (await sync(token)).json()).connections.fatsecret,false);
  assert.equal(env.DB.db.prepare('SELECT count(*) AS count FROM native_pending').get().count, 0);
 });
}

test('chunked base64 handles large buffers without stack overflow', () => {
 const large = new Uint8Array(200_000);
 large.fill(65);
 const encoded = b64(large);
 assert.equal(Buffer.from(encoded, 'base64').length, 200_000);
});

test('PROXY_BASE_URL overrides default proxy origin', async () => {
 env.FATSECRET_PROXY_TOKEN = 'proxy-token';
 env.FATSECRET_PROXY_GATE = 'gate-token';
 env.PROXY_BASE_URL = 'https://custom-proxy.example.test/';
 const seenUrls = [];
 handler = createHandler({
  clock: () => now,
  fetcher: async (url) => {
   seenUrls.push(url);
   return Response.json({ oauth_token: 'req-1', oauth_token_secret: 'sec-1' });
  },
 });
 const token = await login();
 const response = await request('/api/connect/fatsecret', { method: 'POST', token });
 assert.equal(response.status, 200);
 assert.equal(seenUrls[0], 'https://custom-proxy.example.test/api/native-fatsecret');
});

test('sync reports explicit stravaStatus and paginates Strava activities', async () => {
 await request('/internal/configure', {
  method: 'POST',
  token: 'admin-secret',
  json: { provider: 'strava', id: 'client-1', secret: 'strava-secret-123' },
 });
 const token = await login();
 const start = await request('/api/connect/strava', { method: 'POST', token });
 const state = new URL((await start.json()).url).searchParams.get('state');
 let pageCalls = 0;
 handler = createHandler({
  clock: () => now,
  fetcher: async (url) => {
   if (url.includes('/oauth/token')) {
    return Response.json({
     access_token: 'strava-access',
     refresh_token: 'strava-refresh',
     expires_at: now + 3600,
     athlete: { id: 99 },
    });
   }
   pageCalls += 1;
   if (pageCalls === 1) {
    return Response.json(
     Array.from({ length: 100 }, (_, i) => ({
      id: i + 1,
      name: `Run ${i + 1}`,
      sport_type: 'Run',
      start_date: '2026-11-14T07:00:00Z',
      elapsed_time: 1800,
      distance: 5000,
     })),
    );
   }
   return Response.json([
    {
     id: 101,
     name: 'Run 101',
     sport_type: 'Run',
     start_date: '2026-11-14T08:00:00Z',
     elapsed_time: 1200,
     distance: 3000,
    },
   ]);
  },
 });
 const cb = await request(`/oauth/strava/callback?state=${state}&code=abc&scope=read,activity:read_all`);
 assert.match(cb.headers.get('location'), /success=1/);
 const result = await (await sync(token)).json();
 assert.equal(result.stravaStatus, 'complete');
 assert.equal(result.sessions.length, 101);
 assert.equal(pageCalls, 2);
});
