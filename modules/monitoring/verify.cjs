const fs=require('node:fs'), assert=require('node:assert/strict'), yaml=require('yaml')
const {execFileSync}=require('node:child_process')
process.chdir(__dirname)
for(const site of ['eks','aks']){
 const target=site==='eks'?'aks':'eks'
 const content=execFileSync('kubectl',['kustomize','overlays/'+site],{encoding:'utf8'})
 const docs=yaml.parseAllDocuments(content).map(d=>{assert.equal(d.errors.length,0);return d.toJS()})
 const dep=docs.find(x=>x.kind==='Deployment')
 assert.equal(dep.spec.replicas,0)
 const pod=dep.spec.template.spec
 assert.equal(pod.containers.length,3)
 const data={}
 for(const v of pod.volumes.filter(x=>x.configMap))Object.assign(data,docs.find(x=>x.metadata.name===v.configMap.name).data)
 const config=Object.fromEntries(Object.entries(data).map(([key,value])=>[key,yaml.parse(value)]))
 const p=config['prometheus.yml']
 assert.deepEqual(p.global.external_labels,{source_site:site,target_site:target})
 const tasks=p.scrape_configs[0].static_configs
 assert.deepEqual(tasks.map(x=>x.labels.check),['healthz','readyz'])
 for(const task of tasks){
   const key=task.labels.check
   assert.equal(task.targets[0],'https://backend.'+target+'.example.invalid/'+key)
   const http=config['blackbox.yml'].modules[key].http
   const match=new RegExp(http.fail_if_body_not_matches_regexp[0].replaceAll('[[:space:]]','\\s'))
   assert(match.test(JSON.stringify({status:key==='healthz'?'ok':'ready'})))
   for(const body of ['<html>OK</html>','{"status":"unavailable"}','{"status":"read_only"}'])assert(!match.test(body))
   assert.deepEqual(http.valid_status_codes,[200]);assert.equal(http.follow_redirects,false)
 }
 assert.deepEqual(config['alertmanager.yml'].receivers,[{name:'local-only'}])
 assert.equal(config['alertmanager.yml'].route.receiver,'local-only')
 assert(!content.includes('ticket-warm-receiver'))
 assert.equal(config['rules.yml'].groups[0].rules.length,2)
 console.log(site,'->',target,'OK')
}
