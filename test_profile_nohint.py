import json
from playwright.sync_api import sync_playwright
URL='http://127.0.0.1:8790/index.html'
sess=json.load(open('/tmp/sess.json'))
with sync_playwright() as p:
    b=p.chromium.launch(executable_path='/usr/bin/chromium',headless=True,args=['--no-sandbox','--disable-dev-shm-usage'])
    ctx=b.new_context(viewport={'width':412,'height':915},locale='ar-SA')
    page=ctx.new_page()
    logs=[]
    page.on('console',lambda m: logs.append((m.type,m.text[:300])))
    page.on('pageerror',lambda e: logs.append(('pageerror',str(e)[:500])))
    page.goto(URL,wait_until='load',timeout=120000)
    page.evaluate("""(s)=>{localStorage.setItem('dipl-en-sess', JSON.stringify({access_token:s.access_token, refresh_token:s.refresh_token}));}""",sess)
    page.reload(wait_until='load',timeout=120000)
    page.wait_for_timeout(9000)
    if page.locator('#edSnPrompt').count():
        page.locator('#edSnPrompt .edSnNo').first.click(); page.wait_for_timeout(800)
    page.evaluate("()=>{const d=document.querySelector('.ob'); if(d) d.remove();}")
    # no hint, no prior cache: gather must fill from list RPCs
    for name,uid in [('invitee','d5f01297-0a14-445c-ae0a-5e088179a1fd'),('lamis','cb6e91bf-e310-49a8-bbf6-9512c0cd37e4'),('unknown','11111111-2222-3333-4444-555555555555')]:
        r=page.evaluate("""async(uid)=>{try{const r=await window.__edVoiceShare.rpc('ed_social_profile',{p_user:uid});return r&&r.ok?{ok:r.ok,status:r.status,name:r.j&&r.j.display_name,lvl:r.j&&r.j.level,xp:r.j&&r.j.xp,rel:r.j&&r.j.relation,err:r.j&&r.j.error}:{ok:r&&r.ok,status:r&&r.status,err:r&&r.j&&r.j.error};}catch(e){return {err:String(e)}}}""", uid)
        print(name, json.dumps(r,ensure_ascii=False))
    # lessons still work: go home and open first lesson card
    page.evaluate("()=>{const d=document.querySelector('.ob'); if(d) d.remove();}")
    page.locator('#dsNav [data-tab="home"]').first.click()
    page.wait_for_timeout(2500)
    print('home tiles:', page.evaluate("document.querySelectorAll('#edHomeIcons .edhi-tile,#edTrainingIcons > *').length"))
    txt=page.evaluate("()=>document.getElementById('page')?document.getElementById('page').innerText.slice(0,200):''")
    print('home text:', txt.replace('\n',' | ')[:200])
    print('ERR:', [l for l in logs if l[0] in ('error','pageerror') and 'Failed to load' not in l[1]][:6])
    b.close()
