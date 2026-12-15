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
  const mock=t.mock.method(global,'fetch',async()=>Response.json({choices:[{message:{tool_calls:[{function:{name:"nombrar",arguments:'{"g0":"Matemática"}'}}]}}]}))
  assert.equal(await call(valid,''),401)
  assert.equal(await call({...valid,model:'x'}),400)
  assert.equal(await call({...valid,profile:'arbitrary prompt'}),400)
  assert.equal(await call({groups:[['x'.repeat(241)]]}),400)
  assert.equal(mock.mock.callCount(),0)
  assert.equal(await call({...valid,profile:'books'}),200)
  assert.match(JSON.parse(mock.mock.calls[0].arguments[1].body).messages[0].content,/categorías amplias/)
  mock.mock.mockImplementation(async()=>Response.json({}))
  for(let i=0;i<6;i++) assert.equal(await call(valid),502)
  assert.equal(await call(valid),429)
})

test('names follow group IDs even when the model reverses order or merges topics',async t=>{
  const token=randomBytes(32).toString('hex')
  process.env.DEVICE_SHA256=createHash('sha256').update(token).digest('hex')
  process.env.OPENROUTER_API_KEY='mock'
  let labels={g1:'Pastelería',g0:'Álgebra',g2:'Álgebra'}
  t.mock.method(global,'fetch',async()=>Response.json({choices:[{message:{tool_calls:[
    {function:{name:'nombrar',arguments:JSON.stringify(labels)}}]}}]}))
  const call=()=>endpoint(false)({method:'POST',headers:{authorization:'Bearer '+token,
    'x-real-ip':'test2','content-type':'application/json'},body:{groups:[['Algebra'],['Cakes'],['Matrices']]}},
    {setHeader(){},status(n){return {json:body=>[n,body]}}})
  assert.deepEqual(await call(),[200,{names:['Álgebra','Pastelería','Álgebra']}])
  delete labels.g1
  assert.equal((await call())[0],502)
})

test('review accepts eight examples, maps only submitted IDs and leaves legacy limits intact',async t=>{
  const token=randomBytes(32).toString('hex')
  process.env.DEVICE_SHA256=createHash('sha256').update(token).digest('hex')
  process.env.OPENROUTER_API_KEY='mock'
  const labels={g0:'Geometría',review:['g0.7','g0.7','g1.0','g0.8']}
  t.mock.method(global,'fetch',async()=>Response.json({choices:[{message:{tool_calls:[
    {function:{name:'nombrar',arguments:JSON.stringify(labels)}}]}}]}))
  const call=(n,review)=>endpoint(false)({method:'POST',headers:{authorization:'Bearer '+token,
    'x-real-ip':'test3','content-type':'application/json'},body:{groups:[Array(n).fill('Geometría')],review}},
    {setHeader(){},status(n){return {json:body=>[n,body]}}})
  assert.equal((await call(8,false))[0],400)
  assert.equal((await call(9,true))[0],400)
  assert.deepEqual(await call(8,true),[200,{names:['Geometría'],pending:[[0,7]]}])
})

test('isolated groups get separate context and review coordinates remain global',async t=>{
  const token=randomBytes(32).toString('hex')
  process.env.DEVICE_SHA256=createHash('sha256').update(token).digest('hex')
  process.env.OPENROUTER_API_KEY='mock'
  const mock=t.mock.method(global,'fetch',async(_,req)=>{
    const input=JSON.parse(JSON.parse(req.body).messages[1].content)
    const labels=Object.fromEntries(Object.keys(input).map(id=>[id,input[id][id+'.0']]))
    labels.review=['g0.0']
    return Response.json({choices:[{message:{tool_calls:[{function:{name:'nombrar',arguments:JSON.stringify(labels)}}]}}]})
  })
  const result=await endpoint(false)({method:'POST',headers:{authorization:'Bearer '+token,
    'x-real-ip':'test4','content-type':'application/json'},body:{groups:[['A'],['B','C'],['D']],review:true}},
    {setHeader(){},status(n){return {json:body=>[n,body]}}})
  assert.equal(mock.mock.callCount(),2)
  assert.deepEqual(result,[200,{names:['A','B','D'],pending:[[0,0],[1,0]]}])
})
