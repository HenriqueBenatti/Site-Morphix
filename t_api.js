// Fumaça: supabase-js real -> proxy /rest/v1 -> PostgREST -> PostgreSQL com RLS
const http=require('http'),crypto=require('crypto');
const {createClient}=require('@supabase/supabase-js');
const U=JSON.parse(process.env.USERS),SECRET=process.env.JWT_SECRET;
const b64=o=>Buffer.from(typeof o==='string'?o:JSON.stringify(o)).toString('base64url');
const jwt=(sub,role='authenticated')=>{const h=b64({alg:'HS256',typ:'JWT'}),p=b64({sub,role,aud:'authenticated',exp:Math.floor(Date.now()/1000)+3600}),s=crypto.createHmac('sha256',SECRET).update(h+'.'+p).digest('base64url');return h+'.'+p+'.'+s};
const proxy=http.createServer((req,res)=>{const o={host:'127.0.0.1',port:3000,path:req.url.replace(/^\/rest\/v1/,''),method:req.method,headers:req.headers};const r=http.request(o,pr=>{res.writeHead(pr.statusCode,pr.headers);pr.pipe(res)});r.on('error',e=>{res.writeHead(502);res.end(String(e))});req.pipe(r)});
proxy.listen(3100,async()=>{
  const cli=(tok)=>createClient('http://127.0.0.1:3100','anon-key',{auth:{persistSession:false,autoRefreshToken:false},global:{headers:{Authorization:'Bearer '+tok}}});
  const plans=await createClient('http://127.0.0.1:3100','anon-key',{auth:{persistSession:false}}).from('plans').select('code');
  console.log('planos (anon):',plans.data&&plans.data.map(p=>p.code).join(','),plans.error||'');
  const ana=cli(jwt(U.ana.id)),bruno=cli(jwt(U.bruno.id));
  const p=await ana.from('profiles').select('full_name').eq('id',U.ana.id).single();console.log('perfil da Ana:',p.data,p.error||'');
  const x=await bruno.from('profiles').select('full_name').eq('id',U.ana.id);console.log('Bruno lendo perfil da Ana:',x.data,x.error||'');
  proxy.close();process.exit(0)});
