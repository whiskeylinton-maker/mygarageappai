import http from 'node:http'; import fs from 'node:fs';
process.env.SUPABASE_URL='http://rig'; process.env.SUPABASE_SERVICE_ROLE_KEY='k';
const S=await import(process.cwd()+'/site/api/_lib/supabase.js'), W=await import(process.cwd()+'/site/api/_lib/web-analytics.js');
globalThis.fetch=async(u,o)=>{const r=await S.asUser('','service_role','select public.web_track($1)',[JSON.parse(o.body).p]);if(r.error){console.error(r.error.message);return{ok:false,status:500}}return{ok:true,status:200,json:async()=>r.data}};
const OWNER='3c368530-e2b6-41f8-a71b-4b928453649e';
http.createServer(async(req,res)=>{const u=new URL(req.url,'http://x');let b='';for await(const c of req)b+=c;req.query=Object.fromEntries(u.searchParams);try{req.body=JSON.parse(b||'{}')}catch{req.body={}}
 res.status=(c)=>{res.statusCode=c;return res};res.json=(o)=>{res.setHeader('content-type','application/json');res.end(JSON.stringify(o));return res};
 if(req.headers['x-geo']){const[c,r,ci]=req.headers['x-geo'].split('|');Object.assign(req.headers,{'x-vercel-ip-country':c,'x-vercel-ip-country-region':r,'x-vercel-ip-city':encodeURIComponent(ci)})}
 try{ if(u.pathname==='/api/watchtower'){ if(req.query.view==='pulse')return await W.handlePulse(req,res);
   if(req.query.view==='presence')return res.status(204).end();
   const{db,user}=await S.requireSession(req);const o=await db.rpc('is_platform_owner');if(o.data!==true)return res.status(403).json({error:'Not authorized.'});
   if(req.query.probe)return res.json({owner:true}); if(req.query.part==='traffic')return res.json(await W.trafficReport(db,req.query));
   if(req.query.part==='presence')return res.json({available:true,serverNow:new Date(),sessions:[],thresholds:{offlineAfterSeconds:150,idleAfterSeconds:300}});
   return res.json({shops:[],users:[],feedback:[],billing:{available:false,reason:'Local test rig.'},presence:{available:true,sessions:[]}});}
  if(u.pathname==='/api/auth/signup')return req.body.email.startsWith('bad')?res.status(400).json({error:'An account already exists'}):res.json({confirmationRequired:true});
  if(u.pathname.startsWith('/api/'))return res.status(404).json({error:'rig'});
  const f='site/public'+(u.pathname==='/'?'/index.html':u.pathname);if(fs.existsSync(f)){res.setHeader('content-type','text/html; charset=utf-8');return res.end(fs.readFileSync(f))}res.status(404).end();
 }catch(e){res.status(e.status||500).json({error:e.message})}}).listen(4610,()=>console.log('up'));
