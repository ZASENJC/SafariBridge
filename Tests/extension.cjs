const assert = require("node:assert/strict");
const fs = require("node:fs");
const crypto = require("node:crypto");
const { snapshot, applyCommand, openAccount } = require("../Extension/bridge.js");
const manifest = require("../Extension/manifest.json");
const extensionId = crypto.createHash("sha256").update(Buffer.from(manifest.key,"base64")).digest("hex").slice(0,32).replace(/./g,c=>String.fromCharCode(97+parseInt(c,16)));
assert.ok(fs.readFileSync("Mac/Identity.swift","utf8").includes('extensionID = "'+extensionId+'"'));
assert.deepEqual(manifest.permissions.sort(),["alarms","bookmarks","history","nativeMessaging","storage"]);
assert(!manifest.host_permissions);
assert.equal(manifest.action.default_popup,"popup.html");
for (const name of ["popup.html","popup.css","popup.js","icon.png"]) assert.ok(fs.existsSync("Extension/"+name));
const store = {};
const visited = [];
const opened = [];
let serial = 9;
const top = {id:"0",children:["1","2","3"].map(id=>({id,title:"根",parentId:"0",children:[]}))};
const [bar,other] = top.children;
bar.children.push({id:"4",parentId:"1",title:"中文 🧭",url:"https://example.org/?q=alpha#one"});
bar.children.push({id:"5",parentId:"1",title:"另一个",url:"https://example.org/?q=alpha#one"});
bar.children.push({id:"6",parentId:"1",title:"文件夹",children:[{id:"7",parentId:"6",title:"x",url:"https://a.invalid/"}]});
other.children.push({id:"8",parentId:"2",title:"保留",url:"https://other.invalid/"});
const flatten=n=>[n,...(n.children||[]).flatMap(flatten)];
const find=id=>flatten(top).find(n=>n.id===id);
const del=async id=>{
  const folder=find(find(id).parentId);
  folder.children=folder.children.filter(n=>n.id!==id);
};
global.chrome = {
  tabs:{create:async tab=>opened.push(tab)},
  bookmarks:{
    getTree:async()=>structuredClone([top]),
    getSubTree:async id=>structuredClone([find(id)]),
    create:async args=>{
      const node={id:String(serial++),parentId:args.parentId,title:args.title};
      if(args.url!==undefined) node.url=args.url;
      else node.children=[];
      find(args.parentId).children.splice(args.index,0,node);
      return structuredClone(node);
    },
    remove:del,removeTree:del,
    move:async(id,args)=>{
      const n=find(id);
      await del(id);
      find(args.parentId).children.splice(args.index,0,n);
      n.parentId=args.parentId;
    },
    update:async(id,args)=>Object.assign(find(id),args)
  },
  storage:{local:{ get:async k=>({[k]:structuredClone(store[k])}),set:async obj=>Object.assign(store,structuredClone(obj)) }},
  history:{addUrl:async ({url})=>visited.push(url)}
};
const instance = crypto.randomUUID();
(async()=>{
  await openAccount("https://ignored.invalid/");
  assert.deepEqual(opened,[{url:"chrome://settings/syncSetup/advanced",active:true}]);
  const initial=await snapshot();
  if(process.argv[2]) assert.equal(initial.digest,process.argv[2],"Swift/JS fingerprint");
  const tree=structuredClone(initial.tree);
  tree.bar.reverse();
  tree.bar[1].title="改名";
  tree.bar[0].children.push({children:[],title:"new",url:"https://new.invalid/"});
  tree.other.push({children:[],title:"新目录"});
  const target=crypto.createHash("sha256").update(JSON.stringify(tree)).digest("hex");
  const cmd={id:"reverse",instance,expected:initial.digest,tree,target,items:[]};
  const receipt=await applyCommand(cmd,instance);
  assert.equal(receipt.failure,undefined);
  assert.equal(receipt.digest,target);
  assert.deepEqual((await snapshot()).tree,tree);
  assert.equal(bar.children[2].id,"4");
  assert.equal(other.children[0].id,"8");
  assert.deepEqual(await applyCommand(cmd,instance),receipt);
  await assert.rejects(()=>applyCommand(cmd,"bad"),/wrong-instance/);
  const blocked=await applyCommand({...cmd,id:"stale",target:initial.digest},instance);
  assert.equal(blocked.failure,"concurrent-edit");
  const h={id:"hist",instance,items:[{key:"one",url:"https://new.invalid/"},{key:"two",url:"https://new.invalid/"}]};
  assert.equal((await applyCommand(h,instance)).sent.length,2);
  await applyCommand({...h,id:"retry"},instance);
  assert.equal(visited.length,2);
  assert.equal((await applyCommand({id:"blocked",instance,items:[{key:"3",url:"file:///tmp/x"}]},instance)).failure,"scheme");
  assert.equal(visited.length,2);
  console.log("PASS extension identity, fingerprint, nested edits, repeat URLs, stale guard, offline retry");
})().catch(e=>{console.error(e);process.exitCode=1});
