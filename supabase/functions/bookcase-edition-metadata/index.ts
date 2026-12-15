// Bookcase 0.5.9.3. No client-supplied metadata is written to the catalog.
// Deploy with JWT verification enabled. The handler also verifies the token via Auth.
type Dict = Record<string, unknown>;
const object = (v: unknown): Dict => v !== null && typeof v === 'object' && !Array.isArray(v) ? v as Dict : {};
const strings = (v: unknown): string[] => Array.isArray(v) ? v.filter((x): x is string => typeof x === 'string') : [];
const text = (v: unknown, n = 500): string | undefined => typeof v === 'string' && v.trim() ? v.trim().replace(/\u0000/g, '').slice(0,n) : undefined;
const integer = (v: unknown, maximum: number): number | undefined => typeof v === 'number' && Number.isInteger(v) && v > 0 && v <= maximum ? v : undefined;
export function canonicalISBN(value: unknown): string | undefined {
  if (typeof value !== 'string') return;
  let s = value.replace(/[\s-]/g,'').toUpperCase();
  const checksum13 = (x:string) => [...x].reduce((a,c,i) => a + Number(c)*(i%2===0?1:3),0);
  if (/^[0-9]{9}[0-9X]$/.test(s)) {
    if ([...s].reduce((a,c,i)=>a+(c==='X'?10:Number(c))*(10-i),0)%11) return;
    s = '978'+s.slice(0,9); return s+String((10-checksum13(s)%10)%10);
  }
  if (/^97[89][0-9]{10}$/.test(s) && checksum13(s)%10===0) return s;
}
export function parseEdition(raw:unknown,isbn:string):Dict {
  const e = object(raw);
  const key = typeof e.key==='string' ? e.key.match(/^\/(?:books|b)\/(OL[0-9]+M)$/)?.[1] : undefined;
  if (!key || ![...strings(e.isbn_13),...strings(e.isbn_10)].some(s=>canonicalISBN(s)===isbn)) return {isbn,found:false};
  const rawTOC=Array.isArray(e.table_of_contents)?e.table_of_contents:[];
  // Keep a bounded array of useful TOC fields, never arbitrary unbounded source JSON.
  const toc = rawTOC.slice(0,300).map(v=>{
    const item=object(v);
    return {title:text(typeof v==='string'?v:item.title,500),label:text(item.label,150),level:typeof item.level==='number'&&Number.isInteger(item.level)&&item.level>=0&&item.level<=20?item.level:undefined,pagenum:text(item.pagenum,50)};
  }).filter(v=>v.title || v.label);
  // Infer only when explicit Arabic-numbered Chapter labels are consecutive from 1,
  // no label disagrees with its title, and the source TOC was not truncated.
  const nums:number[]=[]; let ambiguous=rawTOC.length>300;
  for (const item of toc) {
    const matches=[item.label,item.title].filter((s):s is string=>!!s).map(s=>s.match(/^chapter\s+(\d+)(?=$|[\s.:-])/i));
    const found=matches.filter((m):m is RegExpMatchArray=>m!==null).map(m=>Number(m[1]));
    if (!found.length) {
      if ([item.label,item.title].some(s=>s && /^chapter\b/i.test(s))) ambiguous=true;
      continue;
    }
    if (found.some(n=>n!==found[0])) ambiguous=true;
    nums.push(found[0]);
  }
  const chapters=!ambiguous && nums.length>=2 && nums.every((n,i)=>n===i+1)?nums.length:undefined;
  return {isbn,found:true,title:text(e.title),page_count:integer(e.number_of_pages,100000),chapter_count:chapters,
    table_of_contents:toc.length?toc:undefined,open_library_edition_id:key,
    publisher:text(strings(e.publishers).join(', ')),publication_date:text(e.publish_date,150),physical_format:text(e.physical_format,150),
    metadata_source:'Open Library',metadata_updated_at:new Date().toISOString()};
}
const json = (body:unknown,status=200) => new Response(JSON.stringify(body),{status,headers:{'Content-Type':'application/json','Cache-Control':'no-store'}});
async function handle(req:Request):Promise<Response> {
  if(req.method!=='POST') return json({error:'POST required'},405);
  const base=Deno.env.get('SUPABASE_URL');
  const admin=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  const anon=Deno.env.get('SUPABASE_ANON_KEY');
  if(!base||!admin||!anon) return json({error:'Server configuration missing'},503);
  const bearer=req.headers.get('Authorization');
  if(!bearer||!/^Bearer [^\s]+$/i.test(bearer)) return json({error:'Sign in required'},401);
  try {
    const userResp=await fetch(`${base}/auth/v1/user`,{headers:{apikey:anon,Authorization:bearer},signal:AbortSignal.timeout(10000)});
    if(!userResp.ok) return json({error:'Sign in required'},401);
    const user=object(await userResp.json());
    if(typeof user.id!=='string'||!user.email_confirmed_at||user.is_anonymous===true) return json({error:'Confirmed account required'},403);
    const bodyText=await req.text();
    if(bodyText.length>2000) return json({error:'Invalid request'},400);
    let body:Dict; try {body=object(JSON.parse(bodyText));} catch{return json({error:'Invalid request'},400);}
    if(typeof body.expected_user!=='string'||body.expected_user.toLowerCase()!==user.id.toLowerCase()) return json({error:'Account changed'},403);
    const isbn=canonicalISBN(body.isbn); if(!isbn) return json({error:'Valid ISBN required'},400);
    async function rpc(name:string,params:Dict):Promise<unknown>{
      const r=await fetch(`${base}/rest/v1/rpc/${name}`,{method:'POST',headers:{apikey:admin!,Authorization:`Bearer ${admin}`,'Content-Type':'application/json'},body:JSON.stringify(params),signal:AbortSignal.timeout(10000)});
      if(!r.ok) throw new Error('Database request failed'); return await r.json();
    }
    const claim=object(await rpc('bookcase_claim_edition_lookup',{p_user:user.id,p_isbn:isbn}));
    if(claim.state==='cached' || (claim.state==='wait' && claim.metadata)) return json(claim.metadata);
    if(claim.state!=='lookup'||typeof claim.claim!=='string') return json({error:'Metadata service busy. Try again shortly.'},429);
    const contact=Deno.env.get('OPEN_LIBRARY_CONTACT');
    const ol=await fetch(`https://openlibrary.org/isbn/${isbn}.json`,{headers:{Accept:'application/json','User-Agent':contact?`Bookcase/0.5.9.3 (${contact})`:'Bookcase/0.5.9.3'},signal:AbortSignal.timeout(15000)});
    let metadata:Dict;
    if(ol.status===404) metadata={isbn,found:false,metadata_source:'Open Library',metadata_updated_at:new Date().toISOString()};
    else {
      if(!ol.ok) return json({error:'Open Library unavailable. You can still enter totals manually.'},503);
      const bytes=await ol.arrayBuffer(); if(bytes.byteLength>2_000_000) return json({error:'Edition response too large'},502);
      metadata=parseEdition(JSON.parse(new TextDecoder().decode(bytes)),isbn);
      // Mismatches or invalid edition data are not negative-cached for 30 days.
      if(metadata.found!==true) return json({error:'Open Library returned an unverified edition'},502);
    }
    return json(await rpc('bookcase_store_edition_metadata',{p_isbn:isbn,p_claim:claim.claim,p_metadata:metadata}));
  } catch {return json({error:'Edition metadata temporarily unavailable'},503);}
}
if(typeof Deno!=='undefined') Deno.serve(handle);
