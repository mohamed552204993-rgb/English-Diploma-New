import json, sys
from playwright.sync_api import sync_playwright

URL = 'http://127.0.0.1:8791/index.html'
sess = json.load(open('/tmp/sess.json'))
HEZ = 'e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f'

with sync_playwright() as p:
    b = p.chromium.launch(executable_path='/usr/bin/chromium', headless=True,
                          args=['--no-sandbox', '--disable-dev-shm-usage'])
    ctx = b.new_context(viewport={'width': 412, 'height': 915}, locale='ar-SA')
    page = ctx.new_page()
    logs = []
    page.on('console', lambda m: logs.append((m.type, m.text[:200])))
    page.on('pageerror', lambda e: logs.append(('pageerror', str(e)[:300])))
    page.goto(URL, wait_until='load', timeout=120000)
    page.evaluate("""(s)=>{localStorage.setItem('dipl-en-sess', JSON.stringify({access_token:s.access_token, refresh_token:s.refresh_token}));}""", sess)
    page.reload(wait_until='load', timeout=120000)
    page.wait_for_timeout(9000)
    # dismiss the notifications-permission prompt if it appears
    if page.locator('#edSnPrompt').count():
        page.locator('#edSnPrompt .edSnNo').first.click()
        page.wait_for_timeout(800)
        print('dismissed edSnPrompt; remaining:', page.locator('#edSnPrompt').count())
    print('tab:', page.evaluate("document.body.getAttribute('data-tab')"))

    # A) leaderboard: click the bottom-nav "المتصدرون" tab
    nav = page.locator('#dsNav [data-tab="leaderboard"]')
    print('nav count:', nav.count())
    if nav.count():
        nav.first.click()
    page.wait_for_timeout(5000)
    print('A. leaderboard visible:', page.evaluate("!!document.querySelector('[data-edlb]')"),
          '| rows:', page.evaluate("document.querySelectorAll('.edlb3-row,[data-lb2-user]').length"))
    page.screenshot(path='/workspace/repo_ed/shot_lb.png', full_page=False)
    el = page.locator('[data-lb2-user="%s"]' % HEZ)
    print('A. hezam rows:', el.count())
    if el.count():
        el.first.click()
        page.wait_for_timeout(3500)
        prof = page.evaluate("""()=>{const p=document.querySelector('.edlb2-prof,#edLbFixProf');return p?{text:p.innerText.slice(0,500),visible:!!(p.offsetWidth||p.offsetHeight)}:null;}""")
        print('A. profile popup:', json.dumps(prof, ensure_ascii=False))
        page.screenshot(path='/workspace/repo_ed/shot_apk_profile_from_lb.png', full_page=False)
        page.evaluate("""()=>{document.querySelectorAll('.edlb2-prof,#edLbFixProf').forEach(e=>e.remove());}""")

    # B) search overlay: open community -> search -> click a result's profile name
    opened = page.evaluate("""()=>{if(window.__edSocialUI&&window.__edSocialUI.open){window.__edSocialUI.open('search');return true;}return false;}""")
    print('B. openSocial(search):', opened)
    page.wait_for_timeout(2500)
    page.evaluate("""()=>{const q=document.querySelector('#edSocQ');if(q){q.value='hezam';const b=document.querySelector('#edSocGo');if(b)b.click();}}""")
    page.wait_for_timeout(4500)
    res_txt = page.evaluate("""()=>{const b=document.querySelector('#edSocResults');return b?b.innerText.slice(0,400):null;}""")
    print('B. search results:', res_txt)
    name_el = page.locator('#edSocResults [data-soc-profile]').first
    print('B. result profile links:', page.locator('#edSocResults [data-soc-profile]').count())
    if page.locator('#edSocResults [data-soc-profile]').count():
        name_el.click()
        page.wait_for_timeout(3500)
        pop = page.evaluate("""()=>{const w=[...document.querySelectorAll('body > div')].filter(d=>d.querySelector('[data-p-back]'));if(!w.length)return null;const x=w[w.length-1];return {text:x.innerText.slice(0,600)};}""")
        print('B. profile popup:', json.dumps(pop, ensure_ascii=False))
        page.screenshot(path='/workspace/repo_ed/shot_profile_from_search.png', full_page=False)
        page.evaluate("""()=>{document.querySelectorAll('[data-p-back]').forEach(b=>b.click());}""")

    # C) friends tab suggestions: click "الملف الشخصي" on a suggestion
    page.evaluate("""()=>{if(window.__edSocialUI&&window.__edSocialUI.open){window.__edSocialUI.open('friends');}}""")
    page.wait_for_timeout(4000)
    print('C. suggestions present:', page.evaluate("!!document.querySelector('[data-fp-suggestions]')"),
          '| open-profile buttons:', page.evaluate("document.querySelectorAll('[data-fp-openprofile]').length"))
    btn = page.locator('[data-fp-openprofile]').first
    if page.locator('[data-fp-openprofile]').count():
        btn.click()
        page.wait_for_timeout(3500)
        pop = page.evaluate("""()=>{const w=[...document.querySelectorAll('body > div')].filter(d=>d.querySelector('[data-p-back]'));if(!w.length)return null;const x=w[w.length-1];return {text:x.innerText.slice(0,600)};}""")
        print('C. profile popup:', json.dumps(pop, ensure_ascii=False))
        page.screenshot(path='/workspace/repo_ed/shot_profile_from_suggestions.png', full_page=False)
        page.evaluate("""()=>{document.querySelectorAll('[data-p-back]').forEach(b=>b.click());}""")

    # D) my profile tab (renderMe) and privacy (renderPrivacy)
    page.evaluate("""()=>{if(window.__edSocialUI&&window.__edSocialUI.open){window.__edSocialUI.open('me');}}""")
    page.wait_for_timeout(3000)
    me_txt = page.evaluate("""()=>{const b=document.querySelector('#edSocBody');return b?b.innerText.slice(0,350):null;}""")
    print('D. renderMe:', json.dumps(me_txt, ensure_ascii=False))
    page.evaluate("""()=>{if(window.__edSocialUI&&window.__edSocialUI.open){window.__edSocialUI.open('privacy');}}""")
    page.wait_for_timeout(3000)
    pv = page.evaluate("""()=>{const b=document.querySelector('#edSocBody');return b?{txt:b.innerText.slice(0,250),hasSelect:!!b.querySelector('#edSocReqFrom')}:null;}""")
    print('D. renderPrivacy:', json.dumps(pv, ensure_ascii=False))
    page.screenshot(path='/workspace/repo_ed/shot_privacy.png', full_page=False)

    errs = [l for l in logs if l[1] in ('error', 'pageerror') and 'Failed to load resource' not in str(l[2])][:10]
    print('\nJS errors:', errs)
    b.close()
