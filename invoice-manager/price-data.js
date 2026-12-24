const DEC=/^-?\d+(?:\.\d+)?$/;
const UINT=/^\d+$/;
const DATE=/^\d{4}-\d{2}-\d{2}$/;
const isNum=x=>typeof x==='string'&&x.length<=128&&DEC.test(x);
const isCount=x=>typeof x==='string'&&x.length<=32&&UINT.test(x);
const text=(x,allowEmpty=false)=>typeof x==='string'&&x.length<=1024&&(allowEmpty||x.trim().length>0);
const isDate=x=>typeof x==='string'&&DATE.test(x)&&Number.isFinite(Date.parse(x))&&new Date(x).toISOString().slice(0,10)===x;
const digits=x=>(x.split('.')[1]||'').length;
const exact=(x,scale)=>{const [a,b='']=x.replace(/^-/,'').split('.');return BigInt(a+b.padEnd(scale,'0'))*(x.startsWith('-')?-1n:1n)};
export function direction(x){if(!isNum(x))throw Error('価格形式が不正です');const n=exact(x,digits(x));return n>0n?'up':n<0n?'down':'zero'}
export function validatePrices(p,month){
 const s=p.price_changes;if(s===undefined)return null;
 if(!s||s.scope!=='delivery_month'||!['total','increases','decreases'].every(k=>isCount(s[k]))||BigInt(s.total)!==BigInt(s.increases)+BigInt(s.decreases)||!Array.isArray(s.items)||s.items.length!==Number(BigInt(s.total)>200n?200n:BigInt(s.total)))throw Error('価格変動集計形式が不正です');
 let up=0,down=0;const seen=new Set();
 for(const x of s.items){
  if(!x||!text(x.vendor)||!text(x.product_name)||!text(x.product_code,true)||!text(x.unit)||!text(x.tax_rate)||!['net','gross'].includes(x.price_basis)||!isDate(x.prior_date)||!isDate(x.delivery_date)||x.prior_date>=x.delivery_date||!x.delivery_date.startsWith(month.slice(0,7))||!isCount(x.observations)||BigInt(x.observations)===0n||!['previous_price','current_price','price_delta','change_pct'].every(k=>isNum(x[k])))throw Error('価格変動明細形式が不正です');
  const scale=Math.max(...['previous_price','current_price','price_delta'].map(k=>digits(x[k]))),a=exact(x.previous_price,scale),b=exact(x.current_price,scale),d=exact(x.price_delta,scale);
  if(a<=0n||b<=0n||d===0n||b-a!==d||(direction(x.change_pct)!=='zero'&&direction(x.change_pct)!==direction(x.price_delta)))throw Error('価格差額が不正です');
  if(d>0n)up++;else down++;
  const key=JSON.stringify([x.vendor,x.product_code,x.product_name,x.unit,x.price_basis,x.tax_rate,x.delivery_date]);if(seen.has(key))throw Error('重複した価格変動');seen.add(key);
 }
 if(BigInt(up)>BigInt(s.increases)||BigInt(down)>BigInt(s.decreases))throw Error('価格変動の件数不整合');
 return s
}
export function filterPrices(s,filter,search){
 if(!s)return [];const q=String(search||'').trim().normalize('NFKC').toLocaleLowerCase('ja');
 return s.items.filter(x=>(filter==='all'||direction(x.price_delta)===filter)&&(!q||[x.vendor,x.product_code,x.product_name,x.unit].some(v=>v.normalize('NFKC').toLocaleLowerCase('ja').includes(q))))
}
// Excel/Sheets formula injection defense for external labels. Numeric fields are validated separately.
export function csvText(v){const s=String(v??'');return /^[\s\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2060-\u206f\uFEFF]*[=+\-@]/u.test(s)||/^[\t\r\n]/.test(s)?"'"+s:s}
export function encodeCsv(rows){return '\uFEFF'+rows.map(r=>r.map(v=>'"'+String(v??'').replaceAll('"','""')+'"').join(',')).join('\r\n')+'\r\n'}
export function priceDemo(){return {scope:'delivery_month',total:'3',increases:'2',decreases:'1',items:[
 {vendor:'架空食材商店',product_code:'D101',product_name:'オリーブオイル',unit:'本',price_basis:'net',tax_rate:'8',prior_date:'2098-12-26',delivery_date:'2099-01-05',previous_price:'1200',current_price:'1380',price_delta:'180',change_pct:'15.00',observations:'1'},
 {vendor:'架空飲料商店',product_code:'D202',product_name:'ミネラルウォーター',unit:'箱',price_basis:'gross',tax_rate:'8',prior_date:'2099-01-02',delivery_date:'2099-01-10',previous_price:'1800',current_price:'1890',price_delta:'90',change_pct:'5.00',observations:'2'},
 {vendor:'架空食材商店',product_code:'',product_name:'小麦粉',unit:'kg',price_basis:'net',tax_rate:'unknown',prior_date:'2099-01-02',delivery_date:'2099-01-11',previous_price:'400',current_price:'360',price_delta:'-40',change_pct:'-10.00',observations:'1'}
 ]}}
