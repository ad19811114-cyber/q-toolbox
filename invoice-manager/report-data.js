const NUM=/^-?\d+(?:\.\d+)?$/;const DATE=/^\d{4}-\d{2}-\d{2}$/;
export const amount=x=>typeof x==='string'&&NUM.test(x)?x:null;
export const count=x=>typeof x==='string'&&/^\d+$/.test(x)?x:null;
export function checkRow(r){if(!r||count(r.purchase_documents)===null||count(r.return_documents)===null)throw Error('件数形式が不正です');for(const key of ['net','tax','gross']){const a=r[key+'_known'],b=r[key+'_complete'];if((a!==null&&amount(a)===null)||typeof b!=='boolean'||(b&&a===null))throw Error('金額形式が不正です')}return r}

export const statementStatus={
 amount_match_candidate:'金額一致候補',
 amount_match_needs_source_review:'一致候補・未確認書類あり',
 difference_candidate:'差額あり',
 incomplete_basis:'金額基準が未確定',
 needs_review:'返品・重複など要確認',
 no_purchase_records:'照合する納品書なし'
};
export function validateStatements(p,month){
 const s=p.statement_close;
 if(s===undefined)return null; // Legacy snapshots must display "not refreshed", not 0.
 if(!s||s.scope!=='period_end_month'||count(s.total)===null||!Array.isArray(s.items)||s.items.length>200||BigInt(s.total)<BigInt(s.items.length)||s.items.length!==Number(BigInt(s.total)>200n?200n:BigInt(s.total)))throw Error('請求書集計形式が不正です');
 for(const x of s.items){
  if(!x||typeof x.vendor!=='string'||!x.vendor.trim()||x.vendor.length>200||typeof x.document_number!=='string'||!x.document_number.trim()||x.document_number.length>200||!DATE.test(x.issue_day)||!DATE.test(x.period_start)||!DATE.test(x.period_end)||x.period_start>x.period_end||!x.period_end.startsWith(month.slice(0,7))||!['net','gross'].includes(x.basis)||count(x.statement_amount)===null||amount(x.known_adjusted)===null||!Object.hasOwn(statementStatus,x.review_status)||x.not_payment_approval!==true)throw Error('請求書明細形式が不正です');
  if(x.difference!==null&&amount(x.difference)===null)throw Error('差額形式が不正です');
  for(const k of ['purchase_documents','verified_credit_documents','unknown_amount_documents','pending_exceptions','duplicate_or_missing_number_groups','unresolved_images'])if(count(x[k])===null)throw Error('照合件数形式が不正です');
  if((x.unknown_amount_documents!=='0'||x.purchase_documents==='0')&&x.difference!==null)throw Error('不完全な照合結果です');
 }
 return s;
}

export function validate(record){if(!record||!DATE.test(record.month)||!record.month.endsWith('-01')||!Number.isFinite(Date.parse(record.refreshed_at)))throw Error('集計形式が不正です');const p=record.payload;if(!p||p.version!==1||!Array.isArray(p.days)||p.days.length>31||!p.queue||p.queue.scope!=='all_store_dates')throw Error('集計形式が不正です');if(p.summary!==null)checkRow(p.summary);else if(p.days.length)throw Error('集計不整合');let seen=new Set();for(const v of p.days){checkRow(v);if(!DATE.test(v.day)||!v.day.startsWith(record.month.slice(0,7))||seen.has(v.day))throw Error('日付不整合');seen.add(v.day)}
for(const key of ['received','review_unresolved','duplicate_marked','shortages','other_exceptions'])if(count(p.queue[key])===null)throw Error('保留件数不正');validateStatements(p,record.month);return record}
const quote=v=>'"'+String(v??'').replaceAll('"','""')+'"';
export function csv(record){validate(record);const {payload:p,month,refreshed_at}=record;const rows=[['区分','対象日','納品書件数','確定返品件数','税抜確認額','税抜完全','税額確認額','税額完全','税込確認額','税込完全','集計作成日時（UTC）','備考']];
const make=(type,day,r)=>[type,day,r?.purchase_documents,r?.return_documents,r?.net_known,r?r.net_complete?'はい':'一部／不明':'',r?.tax_known,r?r.tax_complete?'はい':'一部／不明':'',r?.gross_known,r?r.gross_complete?'はい':'一部／不明':'',new Date(refreshed_at).toISOString(),r?'確認済み分のみ・未処理を含まない':'記録なし（0円を意味しない）'];
rows.push(make('月次',month,p.summary),...p.days.map(x=>make('日次',x.day,x)));
for(const [key,label] of Object.entries({received:'未処理',review_unresolved:'要確認',duplicate_marked:'重複候補',shortages:'欠品',other_exceptions:'その他例外'}))rows.push(['全期間の状況',month,p.queue[key],null,null,null,null,null,null,null,new Date(refreshed_at).toISOString(),label+'（件数・重なりあり）']);
return '\uFEFF'+rows.map(r=>r.map(quote).join(',')).join('\r\n')+'\r\n'}
export function demo(){return {month:'2099-01-01',refreshed_at:new Date().toISOString(),payload:{version:1,summary:{purchase_documents:'3',return_documents:'1',net_known:'27000',tax_known:'1800',gross_known:'19800',net_complete:true,tax_complete:false,gross_complete:false},days:[{day:'2099-01-01',purchase_documents:'2',return_documents:'0',net_known:'20000',tax_known:'1800',gross_known:'19800',net_complete:true,tax_complete:false,gross_complete:false},{day:'2099-01-02',purchase_documents:'1',return_documents:'1',net_known:'7000',tax_known:null,gross_known:null,net_complete:true,tax_complete:false,gross_complete:false}],queue:{scope:'all_store_dates',received:'2',review_unresolved:'3',duplicate_marked:'1',shortages:'1',other_exceptions:'1'},statement_close:{scope:'period_end_month',total:'2',items:[
 {vendor:'架空食材商店',document_number:'DEMO-001',issue_day:'2099-02-01',period_start:'2099-01-01',period_end:'2099-01-31',basis:'net',statement_amount:'20000',known_adjusted:'20000',difference:'0',purchase_documents:'2',verified_credit_documents:'0',unknown_amount_documents:'0',pending_exceptions:'0',duplicate_or_missing_number_groups:'0',unresolved_images:'2',review_status:'amount_match_needs_source_review',not_payment_approval:true},
 {vendor:'架空飲料商店',document_number:'DEMO-002',issue_day:'2099-02-01',period_start:'2099-01-01',period_end:'2099-01-31',basis:'gross',statement_amount:'7900',known_adjusted:'0',difference:null,purchase_documents:'1',verified_credit_documents:'1',unknown_amount_documents:'1',pending_exceptions:'0',duplicate_or_missing_number_groups:'0',unresolved_images:'2',review_status:'incomplete_basis',not_payment_approval:true}
 ]}}}}
