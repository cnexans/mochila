import test from 'node:test'
import assert from 'node:assert/strict'
import {randomBytes,createHash} from 'node:crypto'
import {endpoint} from './lib/service.mjs'
test('authentication, input constraints, upstream isolation, output checks and throttling',async t=>{
  const token=randomBytes(32).toString('hex')
  process.env.DEVICE_SHA256=createHash('sha256').update(token).digest('hex')
  process.env.OPENROUTER_API_KEY='mock'
  const call=(body,auth=token)=>endpoint(false)({method:'POST',headers:{authorization:'Bearer '+auth,'content-type':'application/json'},body},
    {setHeader(){},status(n){return {json:()=>n}}})
  const valid={groups:[['Geometría']]}
  const mock=t.mock.method(global,'fetch',async()=>Response.json({choices:[{message:{content:'["Matemática"]'}}]}))
  assert.equal(await call(valid,''),401)
  assert.equal(await call({...valid,model:'x'}),400)
  assert.equal(await call({groups:[['x'.repeat(241)]]}),400)
  assert.equal(mock.mock.callCount(),0)
  assert.equal(await call(valid),200)
  mock.mock.mockImplementation(async()=>Response.json({}))
  for(let i=0;i<7;i++) assert.equal(await call(valid),502)
  assert.equal(await call(valid),429)
})
