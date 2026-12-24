import test from 'node:test';import assert from 'node:assert/strict';import {csv,validate,demo} from '../invoice-manager/report-data.js';
test('CSV BOM, separate unknown basis, and explicit queue',()=>{const x=csv(demo());assert.ok(x.startsWith('\uFEFF'));assert.ok(x.includes('"一部／不明"'));assert.ok(x.includes('"全期間の状況"'));assert.ok(x.includes('"月次"'));assert.ok(x.includes('"日次"'))});
test('exact large numeric string preserved',()=>{const d=demo();d.payload.summary.net_known='9007199254740993123';assert.ok(csv(d).includes('"9007199254740993123"'))});
test('formula injection, invalid count, cross-month and duplicate rejected',()=>{for(const change of [d=>d.payload.summary.net_known='=1+1',d=>d.payload.queue.received='+1',d=>d.payload.days[0].day='2099-02-01',d=>d.payload.days.push(d.payload.days[0])]){const d=demo();change(d);assert.throws(()=>validate(d))}});
test('empty period not zero, missing amount not zero',()=>{const d=demo();d.payload.summary=null;d.payload.days=[];assert.ok(csv(d).includes('記録なし（0円を意味しない）'));});

test('statement snapshot supports legacy and explicit unknown, rejects invalid closure evidence',()=>{const d=demo();assert.equal(validate(d).payload.statement_close.total,'2');delete d.payload.statement_close;assert.equal(validate(d).payload.statement_close,undefined);for(const change of [d=>d.payload.statement_close.total='0',d=>d.payload.statement_close.items[0].period_end='2099-02-01',d=>d.payload.statement_close.items[1].difference='0',d=>d.payload.statement_close.items[0].not_payment_approval=false,d=>d.payload.statement_close.items[0].review_status='paid']){const d=demo();change(d);assert.throws(()=>validate(d))}});


import {priceCsv,statementCsv} from '../invoice-manager/report-data.js';
import {filterPrices,direction,csvText} from '../invoice-manager/price-data.js';
test('price changes: legacy snapshot, up/down, exact prior month and text search',()=>{
 const d=demo(),s=validate(d).payload.price_changes;assert.equal(s.total,'3');assert.equal(filterPrices(s,'up','').length,2);assert.equal(filterPrices(s,'down','小麦').length,1);assert.equal(filterPrices(s,'all','架空飲料').length,1);assert.equal(filterPrices(s,'all','ｄ１０１').length,1);assert.equal(direction('-0.000'),'zero');delete d.payload.price_changes;assert.equal(validate(d).payload.price_changes,undefined);assert.throws(()=>priceCsv(d))
});
test('reject malformed difference, wrong month, direction or count, duplicates',()=>{
 for(const change of [d=>d.payload.price_changes.items[0].price_delta='181',d=>d.payload.price_changes.items[0].delivery_date='2099-02-01',d=>d.payload.price_changes.items[0].change_pct='-15',d=>d.payload.price_changes.increases='3',d=>{d.payload.price_changes.items[1]=d.payload.price_changes.items[0]},d=>d.payload.price_changes.items[0].prior_date='2098-02-30',d=>d.payload.price_changes.items[0].current_price='=1+1']){const d=demo();change(d);assert.throws(()=>validate(d))}
});
test('price/report CSV explicitly labels candidates, neutralizes dangerous labels and preserves negative amounts',()=>{
 const d=demo();d.payload.price_changes.items[0].vendor='=cmd()';d.payload.statement_close.items[0].document_number='\t=1+1';const a=priceCsv(d),b=statementCsv(d);assert.ok(a.startsWith('\uFEFF'));assert.ok(a.includes("'=cmd()"));assert.ok(a.includes('"-40"'));assert.ok(b.includes("'\t=1+1"));assert.ok(b.includes('未承認'));assert.ok(b.includes('金額基準が未確定'));assert.ok(!b.includes('架空飲料商店","DEMO-002","2099-02-01","2099-01-01","2099-01-31","税込","7900","0","0"'));assert.equal(csvText('安心'), '安心')
});
test('bounded price list has explicit counts and increase-priority truncation',()=>{
 const d=demo();const first=d.payload.price_changes.items[0];d.payload.price_changes={scope:'delivery_month',total:'201',increases:'200',decreases:'1',items:Array.from({length:200},(_,i)=>({...first,product_code:'D'+i}))};assert.equal(validate(d).payload.price_changes.items.length,200);assert.ok(priceCsv(d).includes('全件数 201件'));d.payload.price_changes.items.pop();assert.throws(()=>validate(d))
});
