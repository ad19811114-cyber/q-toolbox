import test from "node:test";
import assert from "node:assert/strict";
import { retryIdempotent } from "../supabase/invoices/retry-idempotent.mjs";
const request = () => ["https://invalid.example/test", {method:"GET"}];
function mock(outcomes, options={}) {
  let clock=1000, calls=0; const delays=[];
  const fetcher=async(_url, init)=>{
    assert.ok(init.signal instanceof AbortSignal);
    const v=outcomes[calls++];
    if (v instanceof Error) throw v;
    return typeof v==="number" ? new Response(null,{status:v}) : v;
  };
  return {
    calls:()=>calls, delays,
    run:()=>retryIdempotent(request,{fetcher,now:()=>clock,wait:async ms=>{delays.push(ms);clock+=ms;},...options})
  };
}
test("normal success: exactly one call",async()=>{const m=mock([200]);assert.equal((await m.run()).status,200);assert.equal(m.calls(),1)});
test("network interruption then recovery",async()=>{const m=mock([new TypeError("network"),200]);assert.equal((await m.run()).status,200);assert.equal(m.calls(),2)});
test("temporary server errors then recovery",async()=>{const m=mock([503,502,200]);assert.equal((await m.run()).status,200);assert.deepEqual(m.delays,[200,400])});
test("persistent failure is returned after three attempts",async()=>{const m=mock([503,503,503,200]);assert.equal((await m.run()).status,503);assert.equal(m.calls(),3)});
test("non-transient errors never retried",async()=>{for(const status of [400,401,402,403,404,409,413,422]){const m=mock([status,200]);assert.equal((await m.run()).status,status);assert.equal(m.calls(),1)}});
test("honors retry-after when within budget",async()=>{const m=mock([new Response(null,{status:429,headers:{"Retry-After":"2"}}),200]);assert.equal((await m.run()).status,200);assert.deepEqual(m.delays,[2000])});
test("does not ignore long retry-after",async()=>{const m=mock([new Response(null,{status:429,headers:{"Retry-After":"60"}}),200]);assert.equal((await m.run()).status,429);assert.equal(m.calls(),1)});
test("budget prevents long retry",async()=>{const m=mock([503,200],{budgetMs:100});assert.equal((await m.run()).status,503);assert.equal(m.calls(),1)});
test("programming error is not retried",async()=>{const m=mock([new RangeError("bad config"),200]);await assert.rejects(m.run(),RangeError);assert.equal(m.calls(),1)});
test("terminal timeout remains a failure",async()=>{const e=new DOMException("timed out","TimeoutError");const m=mock([e,e,e,200]);await assert.rejects(m.run(),{name:"TimeoutError"});assert.equal(m.calls(),3)});
test("each attempt receives fresh replay body",async()=>{let bodies=[],calls=0;const r=await retryIdempotent(()=>["https://invalid.example/test",{method:"POST",body:new Uint8Array([1,2,3])}],{fetcher:async(_,init)=>{bodies.push(init.body);return new Response(null,{status:++calls===1?503:200})},wait:async()=>{}});assert.equal(r.status,200);assert.notEqual(bodies[0],bodies[1]);assert.deepEqual(bodies[0],bodies[1])});
