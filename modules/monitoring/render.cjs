const {execFileSync} = require('node:child_process')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const assert = require('node:assert/strict')
process.chdir(__dirname)
const [source, origin, writeUrl, clientId, tenantId] = process.argv.slice(2)
assert(['eks','aks'].includes(source), 'node render.cjs eks https://remote-host | node render.cjs aks https://remote-host <remote_write url> <client_id> <tenant_id>')
const target = source === 'eks' ? 'aks' : 'eks'
const url = new URL(origin)
assert(['https:','http:'].includes(url.protocol) && url.origin === origin && !/invalid$|localhost$|\.$/.test(url.hostname), 'Use real internal origin only, no trailing slash, path, credentials or query')
// AKS 만: Azure Monitor 로 보내는 주소와 Workload Identity 값. azure/bootstrap-monitor-prometheus 의 terraform output remote_write
const swaps = []
if (source === 'aks') {
  const guid = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/
  const w = new URL(writeUrl)
  assert(w.protocol === 'https:' && w.hostname.endsWith('.metrics.ingest.monitor.azure.com') && /^\/dataCollectionRules\/dcr-[0-9a-f]{32}\/streams\/Microsoft-PrometheusMetrics\/api\/v1\/write$/.test(w.pathname) && w.searchParams.has('api-version'), 'Use remote_write.url from terraform output')
  assert(guid.test(clientId) && guid.test(tenantId) && !clientId.startsWith('00000000-') && !tenantId.startsWith('00000000-'), 'Use remote_write.client_id and remote_write.tenant_id from terraform output')
  swaps.push(
    ['prometheus.yml', 'https://ingest.monitor.example.invalid/dataCollectionRules/dcr-00000000000000000000000000000000/streams/Microsoft-PrometheusMetrics/api/v1/write?api-version=2023-04-24', writeUrl],
    ['prometheus.yml', '00000000-0000-0000-0000-000000000001', clientId],
    ['prometheus.yml', '00000000-0000-0000-0000-000000000002', tenantId],
    ['serviceaccount.yaml', '00000000-0000-0000-0000-000000000001', clientId],
  )
}
const stage = fs.mkdtempSync(path.join(os.tmpdir(), 'ticket-warm-'))
try {
  for (const dir of ['base', 'overlays/'+source]) fs.cpSync(dir,path.join(stage,dir),{recursive:true})
  const dir=path.join(stage,'overlays',source)
  const config=path.join(dir,'prometheus.yml')
  const body=fs.readFileSync(config,'utf8')
  const marker='https://backend.'+target+'.example.invalid'
  assert.equal(body.split(marker).length,3)
  fs.writeFileSync(config,body.replaceAll(marker,origin))
  for (const [file, from, to] of swaps) {
    const f=path.join(dir,file)
    const text=fs.readFileSync(f,'utf8')
    assert.equal(text.split(from).length,2)
    fs.writeFileSync(f,text.replace(from,() => to))
  }
  const k=path.join(dir,'kustomization.yaml')
  fs.writeFileSync(k,fs.readFileSync(k,'utf8').replace('count: 0','count: 1'))
  const result=execFileSync('kubectl',['kustomize',dir],{encoding:'utf8'})
  assert(result.includes('replicas: 1') && !result.includes('.invalid') && result.includes('target_site: '+target))
  if (source === 'aks') assert(result.includes(writeUrl) && !result.includes('00000000-0000-0000-0000-00000000000') && result.split(clientId).length === 3)
  fs.mkdirSync('generated',{recursive:true})
  fs.writeFileSync('generated/'+source+'.yaml',result)
  console.log('generated/'+source+'.yaml',source,'->',target,origin,'(not applied)')
} finally {
  fs.rmSync(stage,{recursive:true,force:true})
}
