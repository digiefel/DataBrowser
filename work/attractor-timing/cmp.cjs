// draws the page with two viewers at the same moments, and counts the pixels that differ
const {chromium}=require('playwright'),fs=require('fs');(async()=>{const b=await chromium.launch({args:['--no-sandbox','--enable-unsafe-webgpu','--ignore-gpu-blocklist','--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader','--use-webgpu-adapter=swiftshader']})
const [,,A,B,n,tag]=process.argv,shots=await Promise.all([A,B].map(async u=>{const p=await b.newPage({viewport:{width:900,height:640},reducedMotion:'reduce'});p.on('pageerror',e=>console.log('E',e.message));p.on('console',m=>m.type()==='error'&&console.log(m.text().slice(0,400)))
await p.goto(`${u}/?count=${n}&frames=1&hold=1#wgpumakie`);await p.waitForFunction(()=>globalThis.bench&&document.querySelector('.live-figure.live'),null,{timeout:60000});await p.waitForTimeout(1500)
return p.evaluate(()=>{const out=[];for(let k=0;k<2;k++){for(let j=0;j<20;j++)bench.step(j===19&&k===1);out.push(document.querySelector('.sky canvas').toDataURL())}return out})}))
shots.forEach((s,i)=>s.forEach((u,k)=>fs.writeFileSync(`/tmp/kit/cmp-${tag}-${i}-${k}.png`,Buffer.from(u.split(',')[1],'base64'))));await b.close()})()
