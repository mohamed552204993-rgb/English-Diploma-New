import json
from playwright.sync_api import sync_playwright
URL='http://127.0.0.1:8790/index.html'
sess=json.load(open('/tmp/sess.json'))
with sync_playwright() as p:
    b=p.chromium.launch(executable_path='/usr/bin/chromium',headless=True,args=['--no-sandbox','--disable-dev-shm-usage'])
    ctx=b.new_context(viewport={'width':412,'height':915},locale='ar-SA')
    page=ctx.new_page()
    logs=[]; reqs=[]
    page.on('console',lambda m: logs.append((m.type,m.text[:300])))
    page.on('pageerror',lambda e: logs.append(('pageerror',str(e)[:500])))
    def on_resp(r):
        if '/rest/v1/' in r.url:
            reqs.append((r.status, r.url.split('/rest/v1/')[-1][:70]))
    page.on('response', on_resp)
    page.goto(URL,wait_until='load',timeout=120000)
    page.evaluate("""(s)=>{localStorage.setItem('dipl-en-sess', JSON.stringify({access_token:s.access_token, refresh_token:s.refresh_token}));}""",sess)
    page.reload(wait_until='load',timeout=120000)
    page.wait_for_timeout(9000)
    if page.locator('#edSnPrompt').count():
        page.locator('#edSnPrompt .edSnNo').first.click(); page.wait_for_timeout(800)
    # dismiss any onboarding dialog
    page.evaluate("""()=>{document.querySelectorAll('.ob,[role=dialog]').forEach(d=>{const x=d.querySelector('button,[data-skip],[data-close]');});}""")
    print('dialogs:', page.evaluate("()=>[...document.querySelectorAll('[role=dialog]')].map(d=>d.id||d.className)"))
    page.evaluate("()=>{const d=document.querySelector('.ob'); if(d) d.remove();}")
    reqs.clear()
    page.evaluate("window.__edSocialUI.open('me')")
    page.wait_for_timeout(9000)
    print('ME:', json.dumps(page.evaluate("()=>{const b=document.querySelector('#edSocBody');return b?b.innerText.slice(0,400):null;}"),ensure_ascii=False))
    print('REQS me:', json.dumps(reqs,ensure_ascii=False)[:1500])
    page.screenshot(path='/workspace/repo_ed/shot_me.png')
    reqs.clear()
    page.evaluate("window.__edSocialUI.open('privacy')")
    page.wait_for_timeout(9000)
    print('PRIV:', json.dumps(page.evaluate("()=>{const b=document.querySelector('#edSocBody');return b?{txt:b.innerText.slice(0,300),sels:b.querySelectorAll('select').length}:null;}"),ensure_ascii=False))
    print('REQS priv:', json.dumps(reqs,ensure_ascii=False)[:800])
    page.screenshot(path='/workspace/repo_ed/shot_privacy.png')
    print('ERR:', [l for l in logs if l[0] in ('error','pageerror') and 'Failed to load' not in l[1]][:6])
    b.close()
