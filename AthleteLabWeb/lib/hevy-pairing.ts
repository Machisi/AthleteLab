const lifetime=24*60*60*1000;
export async function pairingHash(code:string) {return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(code))),b=>b.toString(16).padStart(2,'0')).join('');}
export async function issueHevyCode(db:any,owner:string,now=Date.now()) {
 await db.prepare("DELETE FROM athlete_connections WHERE provider LIKE 'hevy-pair:%' AND updated<=?").bind(now-lifetime).run();
 const code=Array.from(crypto.getRandomValues(new Uint8Array(6)),b=>b.toString(16).padStart(2,'0')).join('').toUpperCase();
 await db.prepare('INSERT INTO athlete_connections(owner,provider,encrypted,updated) VALUES(?,?,?,?)').bind(owner,'hevy-pair:'+await pairingHash(code),'',now).run();
 return {code,expiresAt:new Date(now+lifetime).toISOString()};
}
export async function redeemHevyCode(db:any,code:string,now=Date.now()) {
 if(!/^[A-F0-9]{12}$/.test(code))return null;
 const row=await db.prepare("DELETE FROM athlete_connections WHERE provider=? AND updated>? RETURNING owner").bind('hevy-pair:'+await pairingHash(code),now-lifetime).first();
 return row?.owner||null;
}
