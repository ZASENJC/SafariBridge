// Optional end-to-end test. Only a disposable --user-data-dir is opened.
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const {execFileSync} = require("node:child_process");
const {chromium} = require("../.build/e2e/node_modules/playwright");
const tmp = fs.mkdtempSync(path.join(os.tmpdir(),"SafariBridge-E2E-"));
const library = path.join(tmp,"Library");
const support = path.join(library,"Application Support");
const userData = path.join(support,"Google","Chrome");
const app = path.join(support,"SafariBridge");
const ext = path.resolve("Extension");
const id = fs.readFileSync("Mac/Identity.swift","utf8").match(/"([a-p]{32})"/)[1];
const host = path.join(tmp,"host");
fs.copyFileSync(".build/e2e/test-host",host);
fs.chmodSync(host,0o700);
const manifest = { name:"local.stu.safaribridge", type:"stdio",description:"test-host",path:host,allowed_origins:["chrome-extension://"+id+"/"] };
for(const dir of [userData,path.join(support,"Chromium"),path.join(support,"Google","Chrome for Testing")]) {
  const hosts = path.join(dir,"NativeMessagingHosts");
  fs.mkdirSync(hosts,{recursive:true});
  fs.writeFileSync(path.join(hosts,manifest.name+".json"),JSON.stringify(manifest));
}
const run = action=>execFileSync(".build/e2e/test-engine",[tmp,action],{encoding:"utf8",stdio:["ignore","pipe","inherit"]}).trim();
const active = () => wait(()=>run("tick")==="active",45000);
const channel = file => path.join(app,"Channel",file);
const hasVisit = (worker,suffix) => worker.evaluate(async suffix=>
  (await chrome.history.getVisits({url:"https://example.invalid/"+suffix})).length,suffix);
const hasLast = (worker,suffix) => worker.evaluate(async suffix=>
  (await snapshot()).tree.bar.at(-1)?.url==="https://example.invalid/"+suffix,suffix);
const addChrome = (worker,suffix) => worker.evaluate(async suffix=>{
  const root=(await snapshot()).roots.bar;
  const url="https://example.invalid/"+suffix;
  const created=await chrome.bookmarks.create({parentId:root.id,title:suffix,url});
  await chrome.history.addUrl({url});
  return created.id;
},suffix);
const wait = async(test,timeout=20000)=>{
  const deadline = Date.now()+timeout;
  while(Date.now()<deadline) {
    if(await test()) return;
    await new Promise(r=>setTimeout(r,250));
  }
  throw Error("Timed out waiting for test fixture");
};
let context;
async function launch() {
  context = await chromium.launchPersistentContext(userData,{
    headless:true,channel:"chromium",env:{...process.env,HOME:tmp},
    args:["--disable-extensions-except="+ext,"--load-extension="+ext,"--disable-background-networking","--no-first-run","--disable-sync"]
  });
  const worker=context.serviceWorkers().find(w=>w.url().includes(id)) || await context.waitForEvent("serviceworker",{predicate:w=>w.url().includes(id),timeout:15000});
  assert.equal(worker.url(),"chrome-extension://"+id+"/bridge.js");
  return worker;
}
(async()=>{
  try {
    let w=await launch();
    console.log("Browser",context.browser()?.version(), "test extension active");
    const values = await w.evaluate(async()=>{
      const snap=await snapshot();
      const b=snap.roots.bar;
      const f=await chrome.bookmarks.create({parentId:b.id,title:"Folder 测试"});
      await chrome.bookmarks.create({parentId:f.id,title:"网站 🧭",url:"https://example.invalid/chrome#1"});
      await chrome.bookmarks.create({parentId:f.id,title:"同址",url:"https://example.invalid/chrome#1"});
      await chrome.history.addUrl({url:"https://example.invalid/chrome"});
      return (await chrome.bookmarks.getTree())[0].children.map(n=>[n.id,n.folderType]);
    });
    console.log("Root types",values);
    await context.close();
    context=null;
    console.log("import",run("seed"));
    w=await launch();
    await wait(()=>fs.existsSync(path.join(app,"Channel","hello.json")),15000);
    await wait(()=>run("tick")==="active");
    console.log("PASS actual Chrome files and native handshake");
    run("safari");
    let phase;
    await wait(async()=>{
      phase=run("tick");
      return await w.evaluate(async()=>{
        const snap=await snapshot();
        const history=await chrome.history.getVisits({url:"https://example.invalid/safari"});
        return snap.tree.bar.at(-1)?.url==="https://example.invalid/from-safari" && history.length===1;
      });
    },45000);
    await wait(()=>run("tick")==="active");
    console.log("PASS Safari changes via native messaging and extension APIs");
    await w.evaluate(async()=>{
      const root=(await snapshot()).roots.bar;
      await chrome.bookmarks.create({parentId:root.id,title:"chrome new",url:"https://example.invalid/added"});
      await chrome.history.addUrl({url:"https://example.invalid/added"});
    });
    await wait(()=>{run("tick");return run("verify")==="ok";},45000);
    await active();
    console.log("PASS browser-to-Safari incremental round trip (native import fixture)");
    const popup=async () => {
      const page=await context.newPage();
      await page.goto("chrome-extension://"+id+"/popup.html");
      await page.locator("#dashboard:enabled").waitFor({timeout:9000});
      return page;
    };
    let panel=await popup();
    await wait(async()=>await panel.locator("#arrow").innerText()==="⇄");
    fs.mkdirSync(".build/screens",{recursive:true});
    await panel.locator("body").screenshot({path:".build/screens/extension.png"});
    await panel.locator("#dashboard").click();
    await wait(()=>fs.existsSync(channel("show-dashboard")));
    assert.equal(await panel.isClosed(),true);
    console.log("PASS popup reads live status and requests the macOS dashboard");
    const settingsID=run("settings");
    await wait(()=>fs.existsSync(channel("opened-settings.json"))&&
      JSON.parse(fs.readFileSync(channel("opened-settings.json"),"utf8")).id===settingsID);
    await wait(()=>context.pages().some(p=>p.url().startsWith("chrome://settings/")));
    const nativePage=context.pages().find(p=>p.url().startsWith("chrome://settings/"));
    console.log("PASS extension opened Google settings from native request",nativePage.url());
    await nativePage.close();
    assert.equal(run("toChrome"),"toChrome");
    run("pause");
    run("send");
    assert.equal(run("tick"),"paused");
    panel=await popup();
    await wait(async()=>await panel.locator("#state").innerText()==="已暂停");
    assert.equal(await panel.locator("#arrow").innerText(),"←");
    assert.equal(await hasVisit(w,"send"),0);
    assert.equal(await hasLast(w,"send"),false);
    assert.equal(fs.existsSync(channel("out.json")),false);
    await panel.close();
    run("resume");
    console.log("PASS pause stops both data channels and is reflected in the Chrome popup");
    await wait(async()=>{run("tick");return await hasLast(w,"send") && await hasVisit(w,"send")===1;},45000);
    await active();
    const tempId=await addChrome(w,"ignored-chrome");
    await wait(()=>run("tick")==="conflict",45000);
    assert.equal(run("verify-toChrome"),"ok");
    await w.evaluate(id=>chrome.bookmarks.remove(id),tempId);
    await active();
    console.log("PASS Safari → Chrome bookmarks and history, blocked Chrome → Safari");
    assert.equal(run("toSafari"),"toSafari");
    await addChrome(w,"from-only-chrome");
    await wait(()=>{run("tick");return run("verify-toSafari")==="ok";},45000);
    await active();
    run("deny");
    assert.equal(run("tick"),"conflict");
    assert.equal(fs.existsSync(channel("out.json")),false);
    assert.equal(await hasLast(w,"from-only-chrome"),true);
    assert.equal(await hasVisit(w,"deny"),0);
    console.log("PASS Chrome → Safari bookmarks and history, blocked Safari → Chrome");
    run("revert-safari");
    await active();
    panel=await popup();
    await wait(async()=>await panel.locator("#arrow").innerText()==="→");
    const openTab=context.waitForEvent("page",{timeout:10000});
    await panel.locator("#account").click();
    const google=await openTab;
    await google.waitForURL(/^chrome:\/\/settings\//,{timeout:10000});
    await google.close();
    console.log("PASS popup direction, direct native account page shortcut");
    assert.equal(run("both"),"both");
    await active();
    assert.equal(run("check-final"),"ok");
    assert.equal(await hasVisit(w,"deny"),0);
    console.log("PASS mode changes do not replay disabled visits or lose bookmark alignment");
  } finally {
    if(context) await context.close();
    fs.rmSync(tmp,{recursive:true,force:true});
  }
})().catch(err=>{console.error(err);process.exitCode=1});
