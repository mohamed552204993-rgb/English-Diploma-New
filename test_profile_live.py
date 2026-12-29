import json, time, sys
from playwright.sync_api import sync_playwright

URL = 'http://127.0.0.1:8790/index.html'
sess = json.load(open('/tmp/sess.json'))
HEZ = 'e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f'
LAM = 'cb6e91bf-e310-49a8-bbf6-9512c0cd37e4'
ME = sess['uid']

with sync_playwright() as p:
    b = p.chromium.launch(executable_path='/usr/bin/chromium', headless=True,
                          args=['--no-sandbox', '--disable-dev-shm-usage'])
    ctx = b.new_context(viewport={'width': 412, 'height': 915}, locale='ar-SA')
    page = ctx.new_page()
    logs = []
    page.on('console', lambda m: logs.append(('console', m.type, m.text[:300])))
    page.on('pageerror', lambda e: logs.append(('pageerror', str(e)[:300])))
    api = []
    def on_resp(r):
        if '/rest/v1/rpc/' in r.url:
            api.append((r.request.post_data[:160] if r.request.post_data else '', r.status, r.url.rsplit('/', 1)[-1]))
    page.on('response', on_resp)
    page.goto(URL, wait_until='domcontentloaded', timeout=90000)
    page.evaluate("""(s)=>{localStorage.setItem('dipl-en-sess', JSON.stringify({access_token:s.access_token, refresh_token:s.refresh_token}));}""", sess)
    page.reload(wait_until='domcontentloaded', timeout=90000)
    page.wait_for_timeout(9000)
    print('title:', page.title())
    print('body data-tab:', page.evaluate("document.body.getAttribute('data-tab')"))
    print('voiceShare?', page.evaluate("!!(window.__edVoiceShare&&window.__edVoiceShare.rpc)"))
    print('fallback?', page.evaluate("!!window.__edProfileLiveFallbackUI"))
    print('layers:', page.evaluate("({root:!!window.__edProfileRoot, live:!!window.__edSocialLiveSig, align:!!window.__edSocialAlign, lb:!!window.__edLbFix})"))
    # 1) direct rpc: open hezam's profile through the wrapped rpc (same call the UI makes)
    res = page.evaluate("""async (uid)=>{const r=await window.__edVoiceShare.rpc('ed_social_profile',{p_user:uid});return r;}""", HEZ)
    print('\n[1] rpc ed_social_profile(hezam):', json.dumps(res, ensure_ascii=False)[:900])
    # 2) self profile via null (renderMe path)
    res2 = page.evaluate("""async ()=>{const r=await window.__edVoiceShare.rpc('ed_social_profile',{p_user:null});return r;}""")
    print('\n[2] rpc ed_social_profile(null=self):', json.dumps(res2, ensure_ascii=False)[:700])
    # 3) lamis (friends-only profile -> restricted expected)
    res3 = page.evaluate("""async (uid)=>{const r=await window.__edVoiceShare.rpc('ed_social_profile',{p_user:uid});return r;}""", LAM)
    print('\n[3] rpc ed_social_profile(lamis):', json.dumps(res3, ensure_ascii=False)[:500])
    print('\nAPI calls:', len(api))
    for a in api[:40]: print('  ', a)
    errs = [l for l in logs if l[1] in ('error','pageerror')][:12]
    print('\nerrors:', errs)
    page.screenshot(path='/workspace/repo_ed/shot_home.png')
    b.close()
