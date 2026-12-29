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
    # find first lesson-ish clickable in #page
    info=page.evaluate("""()=>{const els=[...document.querySelectorAll('#page button, #page [role=button], #page a')].filter(e=>e.offsetWidth>0&&e.offsetHeight>0);return els.slice(0,40).map(e=>(e.innerText||e.getAttribute('aria-label')||'').trim().slice(0,40)).filter(Boolean);}""")
    print('clickables:', info[:25])
    # click "المراجعة التراكمية" or a lesson tile
    clicked=page.evaluate("""()=>{const els=[...document.querySelectorAll('#page button, #page [role=button], #page a')];const t=els.find(e=>/درس|ابدأ|تابع|تعلّم/.test(e.innerText||''));if(t){t.click();return (t.innerText||'').slice(0,50);}return null;}""")
    print('clicked:', clicked)
    page.wait_for_timeout(4000)
    print('page after click:', page.evaluate("()=>document.getElementById('page')?document.getElementById('page').innerText.slice(0,220).replace(/\\n+/g,' | '):''"))
    print('ERR:', [l for l in logs if l[0] in ('error','pageerror') and 'Failed to load' not in l[1]][:6])
    b.close()
