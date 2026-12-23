# Re-renders oxide_browser_prototype.html for the parity pass (10.1) with the app's own Inter and JetBrains Mono files, so the reference uses the same fonts as the app. Output: /var/tmp/parity/proto_ob1-4_inter.png. Run: python3 tools/render_prototype_parity.py (needs playwright + chromium).
import asyncio, sys
from playwright.async_api import async_playwright
FONTS = "/home/user/oxide_browser/assets/fonts/"
CSS = """
@font-face{font-family:'InterX';src:url('file://%sInter-Regular.ttf');font-weight:400}
@font-face{font-family:'InterX';src:url('file://%sInter-Medium.ttf');font-weight:500}
@font-face{font-family:'InterX';src:url('file://%sInter-SemiBold.ttf');font-weight:600}
@font-face{font-family:'InterX';src:url('file://%sInter-Bold.ttf');font-weight:700}
@font-face{font-family:'JBX';src:url('file://%sJetBrainsMono-Medium.ttf');font-weight:500}
@font-face{font-family:'JBX';src:url('file://%sJetBrainsMono-Bold.ttf');font-weight:700}
:root{--font:'InterX',sans-serif !important;--mono:'JBX',monospace !important;}
""" % ((FONTS,)*6)
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch()
        pg = await b.new_page(viewport={"width":420,"height":900}, device_scale_factor=1)
        await pg.goto("file:///home/user/oxide_browser_prototype.html")
        await pg.add_style_tag(content=CSS)
        await pg.evaluate("document.fonts.ready")
        for step in [1,2,3,4]:
            await pg.evaluate("""(n)=>{document.querySelectorAll('.onboard-step').forEach((e,i)=>e.classList.toggle('active', i===n-1));}""", step)
            await pg.wait_for_timeout(300)
            el = await pg.query_selector("#screen-onboarding")
            await el.screenshot(path=f"/var/tmp/parity/proto_ob{step}_inter.png")
        await b.close()
asyncio.run(main())
print("done")
